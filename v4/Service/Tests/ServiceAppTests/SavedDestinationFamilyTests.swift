#if DEBUG
import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct SavedDestinationFamilyTests {
  enum ControlTabCase: CaseIterable {
    case remappingOff, remappingOn, capsEscapeControl, capsEscapeControlHeld, physicalControlHeldTab, plainTab,
         rightControl, noEligibleRoute
  }

  @Test(arguments: ControlTabCase.allCases)
  func `Control Tab sequence dispatch preserves remapper fallbacks`(testCase: ControlTabCase) async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let document = try await controlDocument(testCase, layout: layout, url: url)
    let input = ControlInput()
    let keyboard = try input.start(app, testCase: testCase)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard
      .replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, _ in
          input.matches.append(id)
        },
      )
    try await input.verify(testCase, app: app, layout: layout, document: document)
  }

  private func controlDocument(
    _ testCase: ControlTabCase, layout: KeyCodeSystem.Layout.ShortcutLookup, url: URL,
  ) async throws -> ConfigurationDocument {
    let routeRows = testCase == .noEligibleRoute ? [] : ["g", "j"].map { key in
      #"""
      {"id":"\#(key)","name":"\#(key)","commands":[{"openCommand":{"path":"https://example.invalid/\#(key)",\#
      "meta":{"id":"open","name":"Open","enabled":true}}}],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "shortcuts":[{"key":"⇥","modifiers":["^"]},{"key":"\#(key)"}]}}}
      """#
    }
    let source = #"""
    [{"id":"c","name":"Control Tab","groups":[{"id":"g","name":"Control Tab",\#
    "workflows":[\#(routeRows.joined(separator: ","))]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var document = imported.document
    if !routeRows.isEmpty {
      var file = try #require(imported.document.file)
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      document = try await ConfigurationWriter
        .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
        .document
    }
    return document
  }

  @MainActor private final class ControlInput {
    var context: MachPortSystem.EventTap.Context?
    var function = SystemFunctionInput()
    var escape = ModifierRemapInput()
    var escapeDelivery = ModifierRemapping.OutputDelivery()
    var remapTime = Duration.zero
    var emitted: [CGEventFlags] = []
    var matches: [String] = []
    lazy var emit: SystemFunctionInput.Emit = { [weak self] _, _, flags, _ in self?.emitted.append(flags) }
    func start(_ app: NSRunningApplication, testCase: ControlTabCase) throws -> KeyboardActivation {
      let remapEscape = testCase == .capsEscapeControl || testCase == .capsEscapeControlHeld
      if remapEscape {
        _ = escape.session.updateRule(.init(
          source: .escape,
          tapKeyCode: ModifierRemapInput.source,
          holdModifier: .leftControl,
          holdDuration: .milliseconds(200),
        ))
      }
      if [.remappingOn, .capsEscapeControlHeld, .physicalControlHeldTab, .plainTab, .rightControl, .noEligibleRoute]
        .contains(testCase) {
        function.rule = .init()
      }
      let keyboard = KeyboardActivation(
        makeRemapTap: { signature, handler, disrupted in
          .init(
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disrupted,
            operations: .init(
              start: { [self] _, _, newContext in context = newContext; return newContext },
              stop: { _, _, _ in },
            ),
          )
        },
        frontmost: { app },
        canPost: { true },
        hasAccess: { true },
        secureInput: { false },
        postReplay: { _, _ in Issue.record("Unexpected replay") },
      )
      try keyboard.startRemapping(remap: { [self] event in
        let eligible = !escape.logicalControl && escape.session.holdDeadline == nil
        if let forwards = try? function.route(event, eligible: eligible, emit: emit) { return forwards }
        guard remapEscape else { return true }

        remapTime += .milliseconds(10)
        return escape.route(event, at: remapTime, delivery: &escapeDelivery) { _, _ in }.forwards
      }, forwardsContinuation: { [self] in function.forwardingContinuation },
      finishMatch: { [self] event, forwards in
        (try? function.finishMatch(event, forwards: forwards, emit: emit)) ?? false
      }, onDisruption: { _ in })
      return keyboard
    }

    func verify(
      _ testCase: ControlTabCase, app: NSRunningApplication, layout: KeyCodeSystem.Layout.ShortcutLookup,
      document: ConfigurationDocument,
    ) async throws {
      let remapEscape = testCase == .capsEscapeControl || testCase == .capsEscapeControlHeld
      let tap = try #require(context)
      func send(_ type: CGEventType, _ code: UInt16, _ flags: UInt64) throws -> CGEvent? {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
        event.type = type
        event.flags = .init(rawValue: flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
        return tap.deliver(type: type, event: event)
      }
      let flags = try controlFlags(testCase, layout: layout)
      if testCase == .remappingOff || testCase == .remappingOn || remapEscape || testCase == .physicalControlHeldTab {
        let rootFlags = remapEscape ? CGEventFlags.maskNonCoalesced.rawValue : flags
        for id in ["g", "j"] {
          let route = try #require(document.file?.approvedImportedKeyboardRoutes(layout: layout)[id])
          if remapEscape {
            #expect(try send(.keyDown, UInt16(kVK_Escape), rootFlags) == nil)
            if testCase == .capsEscapeControlHeld { try matureEscape() }
          } else {
            _ = try send(.flagsChanged, UInt16(kVK_Control), flags)
          }
          #expect(try send(.keyDown, route.keys[0].code, rootFlags) == nil)
          if testCase == .physicalControlHeldTab || testCase == .capsEscapeControlHeld {
            try await Task.sleep(for: .milliseconds(250))
            #expect(!function.active)
          }
          #expect(try send(.keyUp, route.keys[0].code, rootFlags) == nil)
          if remapEscape {
            #expect(try send(.keyUp, UInt16(kVK_Escape), rootFlags) == nil)
          } else {
            _ = try send(.flagsChanged, UInt16(kVK_Control), CGEventFlags.maskNonCoalesced.rawValue)
          }
          #expect(try send(.keyDown, route.keys[1].code, route.keys[1].flags) == nil)
          #expect(try send(.keyUp, route.keys[1].code, route.keys[1].flags) == nil)
          for _ in 0 ..< 100 where matches.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
          #expect(matches == [id])
          matches.removeAll()
        }
      } else {
        #expect(try send(.keyDown, UInt16(kVK_Tab), flags) == nil)
        #expect(function.active)
        try function.advance(at: #require(function.deadline), emit: emit)
        #expect(emitted.count == 1 && emitted[0].contains(.maskSecondaryFn))
        #expect(try send(.keyUp, UInt16(kVK_Tab), flags)?.type == .flagsChanged)
        #expect(!function.active && matches.isEmpty)
      }
    }

    private func matureEscape() throws {
      guard let deadline = escape.session.holdDeadline else {
        Issue.record("Escape Control hold did not arm")
        return
      }

      try escapeDelivery.send(escape.session.advance(to: deadline)) { event in
        try escape.submit(event) { _, flags in emitted.append(flags) }
      }
      #expect(escape.logicalControl)
    }

    private func controlFlags(
      _ testCase: ControlTabCase, layout: KeyCodeSystem.Layout.ShortcutLookup,
    ) throws -> UInt64 {
      let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      return switch testCase {
      case .plainTab: CGEventFlags.maskNonCoalesced.rawValue
      case .rightControl:
        try #require(compiler.signature(for: .init(key: "⇥", modifiers: [.rightControl]))).flags
      default:
        try #require(compiler.signature(for: .init(key: "⇥", modifiers: [.leftControl]))).flags
      }
    }
  }
}

extension SavedDestinationFamilyTests {
  @Test
  func `individually reviewed website leaves preserve the saved command and leave unsupported siblings unavailable`(
  ) async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let (rows, shadow) = websiteRows()
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    func candidate(_ rows: [String], bridgeDisabled: Bool = true) async throws -> ConfigurationFile {
      try await websiteCandidate(rows, bridgeDisabled: bridgeDisabled, shadow: shadow, url: url)
    }
    var file = try await candidate(rows)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
      .document
    let active = try #require(approved.file)
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["default", "browser", "app"])
    #expect(routes.values
      .allSatisfy { $0.claimsSharedPrefix == true && $0.prefixHoldMilliseconds == nil && $0.allowedBundles.isEmpty })
    #expect(routes["browser"]?.keys.last?.flags != routes["app"]?.keys.last?.flags)

    var partialReview = active
    partialReview.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    #expect(Set(partialReview.approvedImportedKeyboardRoutes(layout: layout).keys) == ["browser", "app"])
    var shadowed = try await candidate(rows, bridgeDisabled: false)
    try shadowed.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(Set(shadowed.legacyKeyboardRoutes(layout: layout, requireMarker: false).keys) == ["browser", "app"])
    var timedOwner = try await candidate(Array(rows.dropFirst()) + rows.prefix(1))
    try timedOwner.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(!timedOwner.hasImportedKeyboardRoutes)
    try await verifyWebsites(approved, layout: layout, routes: routes)
  }

  private func websiteRows() -> ([String], String) {
    let defaultDestination = #"""
    {"openCommand":{"path":"https://example.invalid/a%2Fb?q=x+y#anchor","meta":{"id":"default","name":"Default",\#
    "enabled":true,"notification":"capsule"}}}
    """#
    let (browser, app) = browserFixture()
    let disabledURL = defaultDestination.replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false"#)
    func row(_ id: String, _ leaf: String, _ commands: String, hold: Bool = false) -> String {
      let delay = hold ? #""holdDuration":0.1,"# : ""
      return #"""
      {"id":"\#(id)","name":"\#(id)","execution":"concurrent","commands":[\#(commands)],\#
      "trigger":{"keyboardShortcuts":{\#(delay)"allowRepeat":false,"shortcuts":[{"key":"⇥","modifiers":["^"]},\#
      \#(leaf)]}}}
      """#
    }
    let held = row("default", #"{"key":"y"}"#, defaultDestination, hold: true)
    let explicit = row("browser", #"{"key":"i","modifiers":["^"]}"#, browser)
    let switchSpace = row("app", #"{"key":"i"}"#, disabledURL + "," + app)
    let unsupportedCommand = #"{"scriptCommand":{"meta":{"id":"script","name":"Script","enabled":true}}}"#
    let blocked = row("blocked", #"{"key":"d"}"#, unsupportedCommand)
    let shadow = row("shadow", #"{"key":"y"}"#, unsupportedCommand)
    return ([held, explicit, switchSpace, blocked], shadow)
  }

  private func websiteCandidate(
    _ rows: [String], bridgeDisabled: Bool, shadow: String, url: URL,
  ) async throws -> ConfigurationFile {
    let source = #"""
    [{"id":"c","name":"Example","groups":[{"id":"g","name":"Destinations",\#
    "workflows":[\#(rows.joined(separator: ","))]},{"id":"bridge","name":"Duplicate",\#
    "disabled":\#(bridgeDisabled),"workflows":[\#(shadow)]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(imported.document.file)
    let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "app" })
    let saved = file.configurations[0].groups[0].workflows[index].commands[1]
    guard case var .application(command) = saved.content else { throw CocoaError(.coderInvalidValue) }

    command.action = .open
    command.modifiers = [.switchSpace]
    file.configurations[0].groups[0].workflows[index].commands[1] = .init(
      id: saved.id, name: saved.name, isEnabled: saved.isEnabled, kind: saved.kind,
      content: .application(command), legacyPayload: saved.legacyPayload,
    )
    return file
  }

  private func verifyWebsites(
    _ approved: ConfigurationDocument, layout: KeyCodeSystem.Layout.ShortcutLookup,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
  ) async throws {
    let target = try #require(NSWorkspace.shared.frontmostApplication)
    var opened: [Command.Open] = []
    var notifications = 0
    let runner = ServiceRunner(
      frontmostApplication: { target },
      presentNotification: { _, event in
        if case .success("Default") = event { notifications += 1 }
        return true
      },
      runApplication: { _, _, _ in Issue.record("Unexpected bundle fallback"); return false },
      openOriginalDestination: { opened.append($0) },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(target)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var callbacks: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
        } catch { Issue.record(error) }
        callbacks.append(id)
      },
    )
    try await pressWebsites(tap, layout: layout, routes: routes, callbacks: { callbacks })
    #expect(callbacks == ["default", "browser"])
    for id in ["blocked", "app"] {
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier))
      }
    }
    #expect(opened.map(\.path) == ["https://example.invalid/a%2Fb?q=x+y#anchor", "https://example.invalid/explicit"])
    #expect(opened.first?.application == nil && opened.last?.application?.bundleIdentifier == "com.apple.Safari")
    #expect(notifications == 1)
  }

  private func pressWebsites(
    _ tap: MachPortSystem.EventTap.Context, layout: KeyCodeSystem.Layout.ShortcutLookup,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute], callbacks: () -> [String],
  ) async throws {
    func press(_ signature: KeyboardTriggers.Signature, swallowed: Bool) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
      event.flags = .init(rawValue: signature.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == swallowed)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == swallowed)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.type = .keyUp
      #expect((tap.deliver(type: .keyUp, event: event) == nil) == swallowed)
    }
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    let root = try #require(routes["default"]?.keys.first?.signature)
    try press(#require(compiler.signature(for: .init(key: "⇥", modifiers: [.rightControl]))), swallowed: false)
    for (key, swallowed) in [("d", true), ("i", true), ("z", false)] {
      try press(root, swallowed: true)
      try press(#require(compiler.signature(for: .init(key: key, modifiers: []))), swallowed: swallowed)
    }
    for (index, id) in ["default", "browser"].enumerated() {
      try press(root, swallowed: true)
      try press(#require(routes[id]?.keys.last?.signature), swallowed: true)
      for _ in 0 ..< 200 where callbacks().count <= index { try await Task.sleep(for: .milliseconds(2)) }
    }
  }

  private func browserFixture() -> (String, String) {
    let browser = #"""
    {"openCommand":{"application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari",\#
    "displayName":"Safari","path":"/Applications/Safari.app"},"path":"https://example.invalid/explicit",\#
    "meta":{"id":"browser","name":"Browser","enabled":true}}}
    """#
    let app = #"""
    {"applicationCommand":{"application":{"bundleIdentifier":"com.apple.Safari.WebApp.Example",\#
    "bundleName":"WebApp","displayName":"WebApp","path":"/Example.app"},"action":"peek","meta":{"id":"app",\#
    "name":"App","enabled":true}}}
    """#
    return (browser, app)
  }
}
#endif
