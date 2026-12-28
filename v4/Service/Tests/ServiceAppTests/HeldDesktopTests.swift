#if DEBUG
import AppKit
import Carbon
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct HeldDesktopTests {
  enum Transition: CaseIterable {
    case sameApp, otherApp, focusLost, reload, disable, secure, lostTab, disruption, configuredApp, timeout, userInput
  }

  @Test(arguments: Transition.allCases)
  func desktops(transition: Transition) async throws {
    let (keys, url) = try writeDesktopKeys()
    defer { try? FileManager.default.removeItem(at: url) }
    let document = try await approveDesktopKeys(keys: keys, url: url)
    let input = try DesktopInput()
    input.holdFirstAction = transition == .focusLost
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    defer { keyboard.stop(); runtime.stop() }
    let runner = input.makeRunner()
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let bind: @MainActor () -> Void = { input.bind(document, keyboard: keyboard, runner: runner) }
    try await input.start(transition, runtime: runtime, keyboard: keyboard, url: url, bind: bind)
    let tap = try #require(input.context)
    defer { input.firstCompletion?.resume() }
    try await input.run(transition, tap: tap, runtime: runtime, bind: bind)
    #expect(input.replayed.isEmpty)
  }
}

extension HeldDesktopTests {
  @MainActor final class DesktopInput {
    struct PostedEdge: Equatable {
      let keyCode: UInt16
      let type: CGEventType
      let flags: CGEventFlags
    }

    var app: NSRunningApplication
    let other: NSRunningApplication
    init() throws {
      let app = try #require(NSWorkspace.shared.frontmostApplication)
      self.app = app
      other = try #require(NSWorkspace.shared
        .runningApplications
        .first { $0.activationPolicy == .regular && $0 != app })
    }

    var context: MachPortSystem.EventTap.Context?
    var secure = false
    var held: Set<UInt16> = []
    let notifications = NotificationCenter()
    var posted: [PostedEdge] = []
    var replayed: [CGEventType] = []
    var launches: [String] = []
    var effects: [Int] = []
    var firstCompletion: CheckedContinuation<Void, Never>?
    var actionObservedCancellation = false
    var holdFirstAction = false
    func makeKeyboard() -> KeyboardActivation {
      KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { [self] _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }),
        )
      }, frontmost: { [self] in app }, canPost: { true }, hasAccess: { true }, secureInput: { [self] in secure },
      postReplay: { [self] event, _ in replayed.append(event.type) },
      postPlaybackEvent: { _, _, _ in Issue.record("Unexpected keyboard playback") })
    }

    func makeRuntime(_ keyboard: KeyboardActivation) -> ModifierRemapRuntime {
      let host = ModifierRemapRuntime.Host(
        hasAccess: { true }, secureInput: { [self] in secure }, sessionActive: { true },
        keyHeld: { [self] in held.contains($0) },
        physicalFlags: { [] }, canPost: { true },
        frontmost: { [self] in ModifierRemapRuntime.target(for: app) }, notifications: notifications,
        postSystem: { [self] event, _ in
          posted.append(.init(
            keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
            type: event.type,
            flags: event.flags,
          ))
        },
        postToTarget: { _, _ in Issue.record("Unexpected targeted key post") },
      )
      return ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    }

    func makeRunner() -> ServiceRunner {
      ServiceRunner(
        frontmostApplication: { [self] in app },
        hasAccessibility: { true },
        canPost: { true },
        recordAction: { [self] action in
          if case let .space(.desktop(number)) = action {
            effects.append(number)
          } else if case let .application(.open, bundle, _) = action {
            launches.append(bundle)
          } else { Issue.record("Unexpected workflow") }
        },
        openEditor: { Issue.record("Unexpected editor") },
      )
    }

    func bind(_ document: ConfigurationDocument, keyboard: KeyboardActivation, runner: ServiceRunner) {
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { [self] id, pid in
          if id == "key-1", holdFirstAction {
            await withCheckedContinuation { firstCompletion = $0 }
            actionObservedCancellation = Task.isCancelled
            guard !Task.isCancelled else { return }
          }
          do {
            _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
          } catch { Issue.record(error) }
          if id == "key-1", !holdFirstAction {
            await withCheckedContinuation { firstCompletion = $0 }
            actionObservedCancellation = Task.isCancelled
          }
        },
      )
    }

    func start(
      _ transition: Transition, runtime: ModifierRemapRuntime, keyboard: KeyboardActivation, url: URL,
      bind: @escaping @MainActor () -> Void,
    ) async throws {
      var rule = ModifierRemapping.Document.WorkflowHold()
      rule.isEnabled = true
      if transition == .timeout || transition == .userInput {
        runtime.restoreKeyboardBindings = bind
        try JSONEncoder().encode(ModifierRemapping.Document(workflowHold: rule)).write(to: url)
        runtime.enable(from: url)
        let deadline = ContinuousClock.now + .seconds(3)
        while context == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let initial = try #require(context)
        bind()
        initial.onDisruption(transition == .timeout ? .timeout : .userInput)
        #expect(!keyboard.isRemappingTapEnabled)
        while context === initial, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(context !== initial && runtime.isWorkflowHoldActive && keyboard.isRemappingTapEnabled)
      } else {
        runtime.applyWorkflowHold(rule)
        bind()
      }
    }

    func edge(
      _ tap: MachPortSystem.EventTap.Context, _ code: Int, _ down: Bool, repeat repeating: Bool = false,
      pid: pid_t? = nil, flags: CGEventFlags = .maskNonCoalesced,
    ) throws -> CGEvent? {
      let key = UInt16(code)
      if down { held.insert(key) } else { held.remove(key) }
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
      event.flags = flags
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid ?? app.processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return tap.deliver(type: event.type, event: event)
    }

    func run(
      _ transition: Transition, tap: MachPortSystem.EventTap.Context, runtime: ModifierRemapRuntime, bind: () -> Void,
    ) async throws {
      #expect(try edge(tap, kVK_Tab, true) == nil)
      if transition == .configuredApp || transition == .timeout || transition == .userInput {
        for down in [true, false] {
          #expect(try edge(tap, kVK_ANSI_D, down)?.flags.contains(.maskSecondaryFn) == true)
        }
        #expect(try edge(tap, kVK_ANSI_E, true) == nil)
        #expect(try edge(tap, kVK_ANSI_E, true, repeat: true) == nil)
        #expect(try edge(tap, kVK_ANSI_E, false) == nil)
        #expect(try edge(tap, kVK_Tab, false)?.type == .flagsChanged)
        let deadline = ContinuousClock.now + .seconds(15)
        while launches.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(launches == ["org.example.Editor"])
        return
      }
      for (index, key) in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_4].enumerated() {
        #expect(try edge(tap, key, true) == nil)
        #expect(try edge(tap, key, true, repeat: true) == nil)
        if index == 4 { #expect(try edge(tap, kVK_Tab, false)?.type == .flagsChanged) }
        let downPID = app.processIdentifier
        if index == 0 {
          try await changeSpace(transition)
          if transition == .focusLost {
            firstCompletion?.resume()
            firstCompletion = nil
            let deadline = ContinuousClock.now + .seconds(1)
            while !actionObservedCancellation, ContinuousClock.now < deadline { await Task.yield() }
            #expect(actionObservedCancellation)
            #expect(effects.isEmpty)
            return
          }
        }
        #expect(try edge(tap, key, false, pid: downPID) == nil)
        if index == 1, transition != .sameApp, transition != .otherApp {
          try await interrupt(transition, tap: tap, runtime: runtime, bind: bind)
          return
        }
      }
      firstCompletion?.resume()
      firstCompletion = nil
      let deadline = ContinuousClock.now + .seconds(15)
      while effects.count < 5, ContinuousClock.now < deadline { await Task.yield() }
      #expect(effects == [1, 2, 3, 4, 4])
      #expect(posted.map(\.type) == [.flagsChanged])
      #expect(!actionObservedCancellation)
    }

    func changeSpace(_ transition: Transition) async throws {
      let deadline = ContinuousClock.now + .seconds(15)
      while firstCompletion == nil, ContinuousClock.now < deadline { await Task.yield() }
      try #require(firstCompletion != nil)
      notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
      if transition == .otherApp || transition == .focusLost {
        app = other
        if transition == .focusLost { held.remove(UInt16(kVK_Tab)) }
      }
      notifications.post(
        name: NSWorkspace.didActivateApplicationNotification,
        object: nil,
        userInfo: [NSWorkspace.applicationUserInfoKey: app],
      )
    }

    func interrupt(
      _ transition: Transition, tap: MachPortSystem.EventTap.Context, runtime: ModifierRemapRuntime, bind: () -> Void,
    ) async throws {
      switch transition {
      case .reload: bind()
      case .disable: runtime.applyWorkflowHold(nil)
      case .secure: secure = true
      case .lostTab: held.remove(UInt16(kVK_Tab))
      case .disruption: tap.onDisruption(.timeout)
      default: break
      }
      if transition != .disruption {
        #expect(try edge(tap, kVK_ANSI_3, true)?.flags.contains(.maskSecondaryFn) == false)
        #expect(try edge(tap, kVK_ANSI_3, false) != nil)
      }
      firstCompletion?.resume()
      firstCompletion = nil
      for _ in 0 ..< 20 { await Task.yield() }
      if transition == .disruption {
        #expect(posted == [
          .init(keyCode: UInt16(kVK_Function), type: .flagsChanged, flags: [.maskNonCoalesced, .maskSecondaryFn]),
          .init(keyCode: UInt16(kVK_Function), type: .flagsChanged, flags: .maskNonCoalesced),
        ])
      } else if transition == .secure || transition == .lostTab {
        #expect(posted.map(\.type) == [.flagsChanged])
      }
      #expect(effects == [1])
    }
  }
}

@MainActor
extension HeldDesktopTests {
  func writeDesktopKeys() throws -> ([String], URL) {
    let keys = ["1", "2", "3", "4", "e"]
    let rows = keys.map { key in
      #"""
      {"id":"key-\#(key)","name":"Example","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}
      """#
    }
    let source = #"""
    [{"id":"example","name":"Example","groups":[{"id":"desktop","name":"Desktop",\#
    "workflows":[\#(rows.joined(separator: ","))]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    return (keys, url)
  }

  func approveDesktopKeys(
    keys: [String],
    url: URL,
  ) async throws -> ConfigurationDocument {
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["desktop"]
    for (index, key) in keys.enumerated() {
      let action = key == "e"
        ? #"{"openAppInSpace":{"bundleID":"org.example.Editor"}}"#
        : #"{"desktop":{"_0":\#(index + 1)}}"#
      let row = #"""
      {"id":"step-\#(key)","name":"Action","content":{"navigation":{"_0":\#(action),"metadata":{"id":"step-\#(key)",\#
      "name":"Action","enabled":true}}}}
      """#
      file.configurations[0].groups[0].workflows[index].commands = try [JSONDecoder().decode(
        ConfigurationDocument.CommandRow.self,
        from: Data(row.utf8),
      )]
    }
    await file.migrateLegacyKeyboardTriggers()
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    return try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  }
}
#endif
