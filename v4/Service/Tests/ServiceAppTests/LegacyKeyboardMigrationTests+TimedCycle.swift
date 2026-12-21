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
@testable import WindowFeature
import WorkflowRuntime

extension LegacyKeyboardMigrationTests {
  @Test func `shared timed app cycle replays early remapped taps and dispatches only after the hold`() async throws {
    let app = try injectedKeyboardTarget()
    let (approved, route) = try await approvedTimedCycle(app: app)
    let state = CycleInput()
    let (keyboard, context) = try bindTimedCycle(app: app, approved: approved, state: state)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    func send(_ code: UInt16, _ type: CGEventType) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
      event.flags = .maskNonCoalesced
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      #expect(context.deliver(type: type, event: event) == nil)
    }
    let root = route.keys[0].code, leaf = route.keys[1].code
    try send(root, .keyDown)
    try send(root, .keyUp)
    #expect(state.replay == [root, root])
    try send(root, .keyDown)
    state.focused = false
    try send(root, .keyUp)
    state.focused = true
    try send(root, .keyDown)
    let modifier = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: true))
    modifier.type = .flagsChanged
    modifier.flags = [.maskShift, .maskNonCoalesced]
    modifier.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    _ = context.deliver(type: .flagsChanged, event: modifier)
    try send(root, .keyUp)
    #expect(state.replay == [root, root])
    try send(root, .keyDown)
    try send(leaf, .keyDown)
    try send(root, .keyUp)
    try send(leaf, .keyUp)
    #expect(state.replay == [root, root, root, root, leaf, leaf] && state.delivered.isEmpty)
    try send(root, .keyDown)
    try await Task.sleep(for: .milliseconds(130))
    try send(leaf, .keyDown)
    try send(leaf, .keyUp)
    try send(root, .keyUp)
    let deadline = ContinuousClock.now + .seconds(1)
    while state.delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(state.delivered == ["cycle"] && state.replay.count == 6)
  }

  @Test(arguments: ["plainLast", "timedLast", "leader", "submit", "duplicate"])
  func `a timed function tap follows the saved scoped partial owner`(scenario: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = #"{"openCommand":{"path":"\#(directory.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let label = scenario == "submit" ? "↩" : "a"
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)",\#
    "modifiers":["@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Tap"}}}
    """#
    let tap = row(
      "tap",
      space + #",{"key":"d"}"#,
      command: output,
      options: #""allowRepeat":false,"holdDuration":0.1,"#,
    )
    let sibling = row(
      "blocked",
      space + (scenario == "duplicate" ? #",{"key":"d"}"# : #",{"key":"r"}"#),
      command: #"{"futureCommand":{}}"#,
      options: scenario == "leader" ? #""leaderKey":true,"# : "",
    )
    let draft = try await imported((scenario == "timedLast" ? [sibling, tap] : [tap, sibling]) + [
      row(
        "held",
        #"{"key":"/"},{"key":"t"}"#,
        command: output,
        options: #""allowRepeat":false,"holdDuration":0.1,"keepLastPartialMatch":true,"#,
      ),
      row("one", space + #",{"key":"f"},{"key":"a"}"#, command: folder),
      row("two", space + #",{"key":"/"},{"key":"b"}"#, command: #"{"futureCommand":{}}"#),
    ])
    try verifyCycleDispatch(draft: draft, scenario: scenario)
  }

  private func verifyCycleDispatch(
    draft: ConfigurationWriter.LegacyImport,
    scenario: String,
  ) throws {
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals,
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    guard scenario == "plainLast" else {
      #expect(routes["tap"] == nil)
      return
    }

    let route = try #require(routes["tap"])
    let passive = try #require(routes["held"])
    #expect(passive.guardedPrecedingKeys == [route.keys[0]])
    #expect(route.guardedSharedPlayback == true && route.playbackHoldDuration == 0.1 && route
      .prefixHoldMilliseconds == nil)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    let root = route.keys[0].signature
    #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    #expect(session
      .receive(route.keys[1].signature, at: .milliseconds(1), frontmostBundleIdentifier: scope) == .exact("tap"))
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation.first)
    #expect(session.receive(root, at: .milliseconds(2), frontmostBundleIdentifier: scope) == .partial)
    #expect(session.receive(blocked, at: .milliseconds(3), frontmostBundleIdentifier: scope) == .unavailable)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["tap"] == nil)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["held"] == passive)
  }

  private func approvedTimedCycle(
    app: NSRunningApplication,
  ) async throws -> (ConfigurationDocument, ConfigurationFile.ImportedKeyboardRoute) {
    let bundle = try #require(app.bundleIdentifier)
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowFront","meta":{"id":"step","name":"Cycle","enabled":true}}}
    """#
    let cycle = row(
      "cycle",
      space + #",{"key":"x","modifiers":["fn"]}"#,
      command: focus,
      options: #""allowRepeat":false,"holdDuration":0.1,"#,
    )
    let draft = try await imported(
      [cycle, row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#)],
      bundle: bundle,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let updated = try await ConfigurationWriter.prepareEdit(in: draft.document) { file in
      let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
      file.configurations[0].groups[0].workflows.removeLast(2)
      file.configurations[0].groups.append(.init(
        id: "global",
        name: "Global",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: globals,
      ))
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: updated.document).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["cycle"])
    #expect(route.prefixHoldMilliseconds == 114 && route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
    return (approved, route)
  }

  private func bindTimedCycle(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    state: CycleInput,
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
        )
      },
      frontmost: { state.focused ? app : nil },
      canPost: { true },
      hasAccess: { true },
      secureInput: { false },
      postReplay: { event, pid in
        #expect(pid == app.processIdentifier && event.flags.contains(.maskSecondaryFn))
        #expect(event.type == (state.replay.count.isMultiple(of: 2) ? .keyDown : .keyUp))
        state.replay.append(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
      },
    )
    try keyboard.startRemapping(
      remap: { event in event.event.flags.insert(.maskSecondaryFn); return true },
      onDisruption: { _ in },
    )
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        state.delivered.append(id)
      },
    )
    let context = try #require(tap)
    return (keyboard, context)
  }

  private final class CycleInput {
    var replay: [UInt16] = []
    var delivered: [String] = []
    var focused = true
  }
}
