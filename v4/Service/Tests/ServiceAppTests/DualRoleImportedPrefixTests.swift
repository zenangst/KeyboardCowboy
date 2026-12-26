import AppKit
import Carbon
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct DualRoleImportedPrefixTests {
  struct Variant: Sendable {
    let functionSource: String
    let dualRoleEnabled: Bool
    let terminal: Int
  }

  @MainActor
  private final class PrefixInput {
    struct PostedEdge: Equatable {
      let keyCode: UInt16
      let type: CGEventType
      let flags: CGEventFlags
    }

    let app = RepeatTestApplication()
    var context: MachPortSystem.EventTap.Context?
    var posted: [PostedEdge] = []

    func makeKeyboard() -> KeyboardActivation {
      KeyboardActivation(makeRemapTap: { [self] signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in self.context = context; return context }, stop: { _, _, _ in }),
        )
      }, frontmost: { [app] in app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    }

    func makeRuntime(_ keyboard: KeyboardActivation) -> ModifierRemapRuntime {
      let host = ModifierRemapRuntime.Host(
        hasAccess: { true },
        secureInput: { false },
        sessionActive: { true },
        keyHeld: { _ in false },
        frontmost: { [app] in ModifierRemapRuntime.target(for: app) },
        notifications: NotificationCenter(),
        postSystem: { [self] event, _ in
          posted.append(.init(
            keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
            type: event.type,
            flags: event.flags,
          ))
        },
      )
      return ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    }

    func edge(
      _ tap: MachPortSystem.EventTap.Context,
      _ code: Int,
      _ down: Bool,
      repeat repeating: Bool = false,
      flags: CGEventFlags = .maskNonCoalesced,
    ) throws -> CGEvent? {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: down))
      event.flags = flags
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return tap.deliver(type: event.type, event: event)
    }

    func functionEdge(_ tap: MachPortSystem.EventTap.Context, down: Bool) throws -> CGEvent? {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(kVK_Function), keyDown: down))
      event.type = .flagsChanged
      event.flags = down ? [.maskNonCoalesced, .maskSecondaryFn] : .maskNonCoalesced
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      return tap.deliver(type: .flagsChanged, event: event)
    }
  }

  @Test(arguments: [
    Variant(functionSource: "physical", dualRoleEnabled: true, terminal: kVK_ANSI_D),
    Variant(functionSource: "physical", dualRoleEnabled: true, terminal: kVK_ANSI_E),
    Variant(functionSource: "physical", dualRoleEnabled: false, terminal: kVK_ANSI_D),
    Variant(functionSource: "physical", dualRoleEnabled: false, terminal: kVK_ANSI_E),
    Variant(functionSource: "dualRoleW", dualRoleEnabled: true, terminal: kVK_ANSI_D),
    Variant(functionSource: "dualRoleW", dualRoleEnabled: true, terminal: kVK_ANSI_E),
    Variant(functionSource: "dualRoleW", dualRoleEnabled: false, terminal: kVK_ANSI_D),
    Variant(functionSource: "dualRoleW", dualRoleEnabled: false, terminal: kVK_ANSI_E),
  ])
  func `physical Fn A prefix dispatches imported D and E continuations`(
    _ variant: Variant,
  ) async throws {
    try await exercise(variant)
  }

  private func exercise(_ variant: Variant) async throws {
    let input = PrefixInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    defer { keyboard.stop(); runtime.stop() }
    let bundle = try #require(input.app.bundleIdentifier)
    let terminalName = variant.terminal == kVK_ANSI_D ? "d" : "e"
    let label = "source=\(variant.functionSource), A-rule=\(variant.dualRoleEnabled), terminal=\(terminalName)"
    let document = try await approvedRoutes(bundle: bundle)
    var matched: [String] = []
    keyboard.replace(
      from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { id, _ in matched.append(id) },
    )
    assertIdle(keyboard)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(document.file?.approvedImportedKeyboardRoutes(layout: layout)["fn-a-d"] != nil)
    try installRules(variant.dualRoleEnabled, functionSource: variant.functionSource, runtime: runtime)
    if !keyboard.isRemappingTapEnabled {
      try keyboard.startRemapping(
        remap: { [weak runtime] event in
          guard let runtime, runtime.multiInput.isActive else { return true }

          return runtime.receive(event)
        },
        onDisruption: { _ in },
      )
    }
    let tap = try #require(input.context)
    let fnFlags: CGEventFlags = [.maskNonCoalesced, .maskSecondaryFn]
    if variant.functionSource == "physical" {
      #expect(try input.functionEdge(tap, down: true)?.type == .flagsChanged, "\(label): physical Fn down")
    } else {
      #expect(try input.edge(tap, kVK_ANSI_W, true) == nil, "\(label): W down should be consumed")
      try matureMultiHold(runtime)
      #expect(runtime.multiInput.holdDeadlines.isEmpty, "dualRoleW hold matured at its monotonic deadline")
      #expect(input.posted.contains {
        $0.keyCode == UInt16(kVK_Function) && $0.type == .flagsChanged && $0.flags.contains(.maskSecondaryFn)
      }, "dualRoleW should post Fn-down before A: \(input.posted)")
      #expect(runtime.multiInput.forwardedFlags([]).contains(.maskSecondaryFn),
              "dualRoleW output must be merged before A-source preflight")
      input.posted.removeAll()
    }
    assertIdle(keyboard)
    try await continueSequence(
      input, keyboard: keyboard, matches: { matched }, variant, fnFlags: fnFlags,
    )
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
  }

  private func continueSequence(
    _ input: PrefixInput,
    keyboard: KeyboardActivation,
    matches: () -> [String],
    _ variant: Variant,
    fnFlags: CGEventFlags,
  ) async throws {
    let tap = try #require(input.context)
    let terminalName = variant.terminal == kVK_ANSI_D ? "d" : "e"
    let label = "source=\(variant.functionSource), A-rule=\(variant.dualRoleEnabled), terminal=\(terminalName)"
    let aFlags: CGEventFlags = variant.functionSource == "physical" ? fnFlags : .maskNonCoalesced
    let aDown = try input.edge(tap, kVK_ANSI_A, true, flags: aFlags)
    #expect(aDown == nil, "\(label): A down return value was \(String(describing: aDown))")
    #expect(keyboard.importedSession?.hasPendingPrefix == true,
            "\(label): pending prefix was \(String(describing: keyboard.importedSession?.hasPendingPrefix))")
    let aUp = try input.edge(tap, kVK_ANSI_A, false, flags: aFlags)
    #expect(aUp == nil, "\(label): A up return value was \(String(describing: aUp))")
    #expect(keyboard.importedSession?.hasPendingPrefix == true,
            "\(label): pending after A up = \(String(describing: keyboard.importedSession?.hasPendingPrefix))")
    #expect(input.posted.allSatisfy { $0.keyCode != UInt16(kVK_ANSI_A) && $0.keyCode != UInt16(kVK_Control) })
    let terminalFlags = variant.functionSource == "physical" ? fnFlags : .maskNonCoalesced
    let terminalDown = try input.edge(tap, variant.terminal, true, flags: terminalFlags)
    #expect(terminalDown == nil, "\(label): terminal down return value was \(String(describing: terminalDown))")
    await waitForMatches(matches, count: 1)
    #expect(matches() == ["fn-a-\(terminalName)"], "\(variant): matched workflows were \(matches())")
    _ = try input.edge(tap, variant.terminal, false, flags: terminalFlags)
    if variant.functionSource == "physical" {
      _ = try input.functionEdge(tap, down: false)
    } else {
      _ = try input.edge(tap, kVK_ANSI_W, false)
    }
    #expect(input.posted.allSatisfy { $0.keyCode != UInt16(kVK_ANSI_A) && $0.keyCode != UInt16(kVK_Control) })
  }

  private func approvedRoutes(bundle: String) async throws -> ConfigurationDocument {
    let legacy = LegacyKeyboardMigrationTests()
    let rows = ["d", "e"].map { key in
      legacy.row(
        "fn-a-\(key)",
        #"{"key":"a","modifiers":["fn"]}"# + "," + #"{"key":"\#(key)","modifiers":["fn"]}"#,
      )
    }
    let pending = try await legacy.imported(rows, bundle: bundle).document
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(pending.file)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    return try await ConfigurationWriter.prepareActivationApproval(
      in: ConfigurationReader.parse(file.encoded()),
    )
    .document
  }

  private func assertIdle(_ keyboard: KeyboardActivation) {
    #expect(keyboard.binding != nil)
    #expect(keyboard.originalLayout?.isCurrent == true)
    #expect(keyboard.pending == nil)
    #expect(keyboard.peek == nil)
    #expect(keyboard.binding?.matcher.pendingChordCount == 0)
    #expect(keyboard.binding?.matcher.pressedLeader == nil)
    #expect(keyboard.importedSession?.hasPendingPrefix != true)
    #expect(keyboard.importedSession?.hasHeldPrefix != true)
  }

  private func installRules(
    _ dualRoleEnabled: Bool,
    functionSource: String,
    runtime: ModifierRemapRuntime,
    typingProtectionEnabled: Bool = false,
  ) throws {
    var rules: [ModifierRemapping.Rule] = []
    if dualRoleEnabled {
      try rules.append(#require(ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A),
        holdModifier: .leftControl, holdDuration: .milliseconds(125),
      )))
    }
    if functionSource == "dualRoleW" {
      try rules.append(#require(ModifierRemapping.Rule(
        source: .keyCode(UInt16(kVK_ANSI_W)), tapKeyCode: UInt16(kVK_ANSI_W),
        holdModifier: .function, holdDuration: .milliseconds(125),
      )))
    }
    try runtime.installDualRoleRules(rules, typingProtectionEnabled: typingProtectionEnabled)
  }

  private func matureMultiHold(_ runtime: ModifierRemapRuntime) throws {
    let deadline = try #require(runtime.multiInput.holdDeadlines[UInt16(kVK_ANSI_W)])
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    try runtime.sendMulti(runtime.multiInput.advance(to: deadline))
  }

  private func waitForMatches(_ matches: () -> [String], count: Int) async {
    let deadline = ContinuousClock.now + .milliseconds(100)
    while matches().count < count, ContinuousClock.now < deadline { await Task.yield() }
  }
}

extension DualRoleImportedPrefixTests {
  @Test
  func `a dual-role source dispatches the active imported held continuation`() async throws {
    let input = PrefixInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    defer { keyboard.stop(); runtime.stop() }
    let bundle = try #require(input.app.bundleIdentifier)
    let document = try await approvedRoutes(bundle: bundle)
    var matched: [String] = []
    keyboard.replace(
      from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { id, _ in matched.append(id) },
    )
    try installRules(true, functionSource: "physical", runtime: runtime, typingProtectionEnabled: true)
    let tap = try #require(input.context)
    let root = KeyboardTriggers.Signature(keyCode: UInt16(kVK_Space), flags: CGEventFlags.maskNonCoalesced.rawValue)
    let leaf = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_A), flags: root.flags)
    keyboard.importedSession = .init(rules: [
      .init(
        workflowID: "fn-a-d", signature: root, allowedBundleIdentifiers: [bundle], continuation: [leaf],
        allowRepeat: false, holdDuration: .milliseconds(100), keepLastPartialMatch: true,
      ),
    ])
    let prior = keyboard.startedAt.duration(to: .now) - .milliseconds(101)
    _ = keyboard.importedSession?.keyDown(root, isRepeat: false, bundle: bundle, at: prior)

    try #require(keyboard.importedSession?.hasHeldPrefix == true)
    #expect(try input.edge(tap, kVK_ANSI_A, true) == nil)
    #expect(runtime.multiInput.holdDeadlines.isEmpty)
    #expect(keyboard.importedSession?.hasHeldPrefix == true)
    #expect(try input.edge(tap, kVK_ANSI_A, true, repeat: true) == nil)
    #expect(try input.edge(tap, kVK_ANSI_A, false) != nil)
    await waitForMatches({ matched }, count: 1)
    #expect(matched == ["fn-a-d"])
    #expect(input.posted.isEmpty)
  }
}
