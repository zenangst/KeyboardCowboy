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
  @Test(arguments: [false, true], ["success", "noop", "focus"])
  func `concurrent key rows dispatch complete sequences and stop on lost focus`(
    shared: Bool,
    scenario: String,
  ) async throws {
    let (app, approved) = try await approvedConcurrentKeys(shared: shared)
    var calls: [[String]] = []
    let runner = ServiceRunner(
      frontmostApplication: { scenario == "focus" && !calls.isEmpty ? nil : app },
      hasAccessibility: { true },
      canPost: { true },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        calls.append(sequence.layoutPlayback?.keys.map(\.label) ?? [])
        return scenario != "noop"
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    do {
      _ = try await runner.run(
        "ok",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
    } catch { #expect(scenario == "focus") }
    let expected = shared ? [["a", "b"], ["c", "d"], ["f"]] : [["a"], ["f"]]
    #expect(calls == (scenario == "success" ? expected : [expected[0]]))
  }

  private func approvedConcurrentKeys(
    shared: Bool,
  ) async throws -> (NSRunningApplication, ConfigurationDocument) {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func chain(_ id: String, _ key: String, last: String) -> String {
      let trigger = shared ? #"""
      {"key":"⎋","modifiers":["fn"]},{"key":"\#(key)","modifiers":["fn"]}
      """# : #"{"key":"\#(key)","modifiers":["@"]}"#
      let outputs = shared ? [["a", "b"], ["c", "d"], [last]] : [["a"], [last]]
      let commands = outputs.enumerated().map { index, labels in
        let keys = labels.map { #"{"key":"\#($0)","modifiers":["@"]}"# }.joined(separator: ",")
        return #"""
        {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(keys)]}}},\#
        "meta":{"id":"step\#(index)","name":"Key","enabled":true}}}
        """#
      }
      return row(id, trigger, command: commands.joined(separator: ","))
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"concurrent""#)
    }
    let draft = try await imported(
      [chain("ok", "e", last: "f"), chain("submit", "j", last: "↩")],
      bundle: app.bundleIdentifier,
    )
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["ok"])
    #expect(routes["submit"] == nil && route.concurrentKeys == true && route.concurrentMenus == nil)
    #expect(route.dispatchesRepeat == true && !route.usesPlaybackEdges && (route.claimsSharedPrefix == true) == shared)
    file.configurations[0].groups[0].workflows[0].execution = "serial"
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["ok"] == nil)
    return (app, approved)
  }

  @Test(arguments: [0, 1, 2, 3], [false, true])
  func `serial keyboard triples stop at the first unchanged step`(successes: Int, shared: Bool) async throws {
    let (app, approved) = try await approvedSerialTriple(shared: shared)
    var calls: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app && sequence.meta.delay == 5)
        calls.append(sequence.meta.id)
        return calls.count <= successes
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    _ = try await runner.run(
      "ok",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(calls == Array(["step0", "step1", "step2"].prefix(successes + 1)))
  }

  private func approvedSerialTriple(
    shared: Bool,
  ) async throws -> (NSRunningApplication, ConfigurationDocument) {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func triple(_ id: String, _ key: String, _ last: String, lane: String = "serial") -> String {
      let commands = ["⎋", "g", last]
        .enumerated()
        .map { index, label in
          #"""
          {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)"}]}}},\#
          "meta":{"id":"step\#(index)","name":"Key","enabled":true,"delay":5}}}
          """#
        }
        .joined(separator: ",")
      let trigger = shared
        ? #"{"key":"⎋","modifiers":["fn"]},{"key":"\#(key)"}"#
        : #"{"key":"\#(key)","modifiers":["@"]}"#
      return row(id, trigger, command: commands)
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(lane)""#)
    }
    let draft = try await imported(
      [triple("ok", "e", "⇥"), triple("submit", "j", "↩"), triple("parallel", "u", "⇥", lane: "concurrent")],
      bundle: app.bundleIdentifier,
    )
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) })
    try #require(Set(routes.keys) == ["ok"] && routes["ok"]?.dispatchesRepeat == true)
    if shared {
      let keys = try #require(routes["ok"]?.keys)
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: "org.example.Other") == .noMatch)
      #expect(session
        .receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .partial)
      #expect(session
        .receive(keys[1].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .exact("ok"))
      let blocked = try #require(rules.first { $0.workflowID == "submit" }?.continuation.first)
      #expect(session
        .receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .partial)
      #expect(session.receive(blocked, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .unavailable)
    }
    return (app, approved)
  }

  @Test(arguments: ["menu", "text", "key"])
  func `serial keyboard pairs require explicit review and a successful first step`(kind: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let approved = try await approveSerialPairs(app: app, layout: layout, kind: kind)
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let expected: Set<String> = kind == "key" ? ["pair", "parallel"] : ["pair"]
    try #require(Set(routes.keys) == expected && routes["pair"]?.keyboardPairDigest != nil)
    if kind ==
      "key" { #expect(routes["parallel"]?.concurrentKeys == true && routes["parallel"]?.dispatchesRepeat == nil) }
    let signature = try #require(routes["pair"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other", at: .zero).match == .noMatch)
    #expect(session.keyDown(signature, isRepeat: false, bundle: app.bundleIdentifier, at: .milliseconds(1))
      .match == .exact("pair"))
    #expect(session.keyDown(signature, isRepeat: true, bundle: app.bundleIdentifier, at: .milliseconds(2))
      .match != .exact("pair"))
    var recorded: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .originalMenuBar: recorded.append("menu")
        case .text: recorded.append("text")
        case let .keyboardSequence(sequence): recorded.append(sequence.meta.id == "end" ? "end" : "key")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("pair", origin: origin) }
    #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .succeeded)
    #expect(recorded == [kind, "end"])

    try await verifyInterruptedPair(
      app: app,
      approved: approved,
      origin: origin,
      kind: kind,
    )
  }

  private func approveSerialPairs(
    app: NSRunningApplication,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    kind: String,
  ) async throws -> ConfigurationDocument {
    func key(_ id: String, _ label: String) -> String {
      #"""
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)"}]}}},\#
      "meta":{"id":"\#(id)","name":"Key","enabled":true}}}
      """#
    }
    let first = switch kind {
    case "menu": #"""
      {"menuBarCommand":{"meta":{"id":"start","name":"Menu","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
      {"menuItem":{"name":"Select All"}}]}}
      """#
    case "text": #"""
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"()","mode":"Typing","actions":[],"meta":{"id":"start",\#
      "name":"Insert","enabled":true}}}}}}
      """#
    default: key("start", "a")
    }
    func pair(_ id: String, _ trigger: String, _ output: String, execution: String = "serial") -> String {
      row(
        id,
        #"{"key":"\#(trigger)","modifiers":["@"]}"#,
        command: first + "," + key("end", output),
        options: #""allowRepeat":false,"#,
      )
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
    }
    let draft = try await imported(
      [pair("pair", "g", "←"), pair("submit", "b", "↩"), pair("parallel", "m", "←", execution: "concurrent")],
      bundle: app.bundleIdentifier,
    )
    let before = try #require(draft.document.file)
    #expect(!before.hasImportedKeyboardRoutes)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    #expect(pending.file?.requiresActivationReview == true)
    return try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  }

  private func verifyInterruptedPair(
    app: NSRunningApplication,
    approved: ConfigurationDocument,
    origin: WorkflowRuntime.Origin,
    kind: String,
  ) async throws {
    var current: NSRunningApplication? = app
    var count = 0
    let moved = ServiceRunner(
      frontmostApplication: { current },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { _ in
        count += 1
        current = nil
      },
      openEditor: {},
    )
    defer { moved.stop() }
    moved.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.workflowFailed) {
      try await moved.run("pair", origin: origin, matchedApplication: app)
    }
    #expect(count == 1)

    guard kind != "text" else { return }

    var posts = 0
    let failed = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      pickOriginalMenuBar: { _, _ in false },
      postKeyboardSequence: { _, _, _ in posts += 1; return false },
      openEditor: {},
    )
    defer { failed.stop() }
    failed.loadConfiguration(approved)
    #expect(try await failed.run("pair", origin: origin, matchedApplication: app) == .noOp)
    #expect(posts == (kind == "key" ? 1 : 0))
  }
}
