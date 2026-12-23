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
  @Test(arguments: ["isolated", "repeat", "duplicate", "timed", "missingRevision", "unreviewed"])
  func `scoped shell ownership never grants access to dormant global leaves`(_ scenario: String) async throws {
    let root = #"{"key":"⎋","modifiers":["fn"]},"#
    let leaf = #"{"key":"x","modifiers":["fn"]}"#
    let shell = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"fixture only"}},"meta":{"id":"s",\#
    "enabled":true,"name":"Shell"}}}
    """#
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"sample","mode":"Instant","actions":[],"meta":{"id":"t",\#
    "name":"","enabled":true}}}}}}
    """#
    let options = scenario == "repeat" ? #""allowRepeat":true,"# : scenario == "timed" ? #""holdDuration":0.1,"# : ""
    let draft = try await imported([
      row("script", root + leaf, command: shell, options: options)
        .replacingOccurrences(of: #""commands":"#, with: #""execution":"concurrent","commands":"#),
      row(
        "text",
        root + (scenario == "duplicate" ? leaf : #"{"key":"i","modifiers":["fn"]}"#),
        command: text,
        options: #""allowRepeat":false,"#,
      ),
    ])
    try verifyDormantGlobalShell(draft: draft, scenario: scenario)
  }

  private func verifyDormantGlobalShell(
    draft: ConfigurationWriter.LegacyImport,
    scenario: String,
  ) throws {
    var file = try #require(draft.document.file)
    let global = file.configurations[0].groups[0].workflows.removeLast()
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [global],
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = scenario == "unreviewed"
    #expect(file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload == nil)
    if scenario == "missingRevision" {
      file.configurations[0].groups[0].workflows[0].commands[0].inlineShellRevision = nil
    }
    let candidate = file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["script"]
    guard scenario == "isolated" else {
      #expect(candidate == nil)
      return
    }

    var rules: [KeyboardTriggers.Rule] = []
    let ordinary = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let sibling = try #require(ordinary["text"]?.keys.last?.signature)
    let route = try #require(candidate)
    #expect(route.isolatedShellContinuations?.map(\.signature) == [sibling])
    let keys = route.keys.map(\.signature)
    for granted in [false, true] {
      let reservation = try #require(rules.first { $0.workflowID == "script" })
      let matcher = KeyboardTriggers.Matcher(rules: rules + (granted ? route.isolatedShellRules(for: reservation) : []))
      var session = KeyboardTriggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
      func send(_ index: Int, _ app: String) -> KeyboardTriggers.SequenceMatch {
        session.receive(keys[index], at: .zero, frontmostBundleIdentifier: app)
      }
      #expect(send(0, scope) == (granted ? .partial : .noMatch))
      #expect(send(1, scope) == (granted ? .exact("script") : .noMatch))
      #expect(send(0, scope) == (granted ? .partial : .noMatch))
      #expect(session
        .receive(sibling, at: .zero, frontmostBundleIdentifier: scope) == (granted ? .unavailable : .noMatch))
      #expect(send(0, "other") == .partial)
      #expect(session.receive(sibling, at: .zero, frontmostBundleIdentifier: "other") == .exact("text"))
      #expect(send(0, scope) == (granted ? .partial : .noMatch))
      #expect(send(1, "other") == .noMatch)
    }
  }

  @Test(arguments: ["reserved", "timed", "repeat", "duplicate", "disabled"])
  func `scoped shell review requires an independently reviewed untimed owner`(scenario: String) async throws {
    let root = #"{"key":"⇥","modifiers":["fn"]}"#
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},"properties":["title"],\#
    "value":"Fixture"}],"meta":{"id":"press","name":"","enabled":true}}}
    """#
    let shell = #"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"fixture only"}},"meta":{"id":"s","enabled":true,\#
    "name":"Shell"}}}
    """#
    let branch = scenario == "duplicate" ? root : #"{"key":"p"}"#
    let options = scenario == "timed" ? #""holdDuration":0.05,"# : scenario == "repeat" ? #""allowRepeat":true,"# : ""
    let draft = try await imported([
      row("owner", root + "," + root, command: button),
      row("script", root + "," + branch + #",{"key":"r"}"#, command: shell, options: options)
        .replacingOccurrences(of: #""commands":"#, with: #""execution":"concurrent","commands":"#),
    ])
    try await verifyShellOwner(draft: draft, scenario: scenario)
  }

  private func verifyShellOwner(
    draft: ConfigurationWriter.LegacyImport,
    scenario: String,
  ) async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    func candidate() -> ConfigurationFile.ImportedKeyboardRoute? {
      file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["script"]
    }
    #expect(candidate() == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file = try #require(try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
      .file)
    if scenario == "disabled" { file.configurations[0].groups[0].workflows[0].isEnabled = false }
    if scenario == "reserved" {
      let route = try #require(candidate())
      #expect(route.allowedBundles == [scope] && route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
      var rules: [KeyboardTriggers.Rule] = []
      let ordinary = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      #expect(ordinary["script"] == nil)
      let index = try #require(rules.firstIndex { $0.workflowID == "script" })
      #expect(!rules[index].isAvailable)
      rules[index] = KeyboardActivation.sharedShellRule(rules[index], binding: route)
      #expect(!rules[index].allowRepeat && rules[index].requiresOwnedPrefix)
      for (bundle, owner, script) in [
        (scope, true, true),
        (scope, false, true),
        (scope, true, false),
        ("other", true, true),
      ] {
        var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
        let matches = route.keys.map { key in
          session
            .receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle) {
              $0 == "owner" ? owner : script
            }.match
        }
        if !owner || bundle != scope {
          #expect(matches == [.noMatch, .noMatch, .noMatch])
        } else { #expect(matches == [.partial, .partial, script ? .exact("script") : .unavailable]) }
      }
    } else { #expect(candidate() == nil) }
  }

  @Test(arguments: ["duplicate", "different", "timed"])
  func `scoped button does not fire on a global continuation`(_ scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
    "properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let stroke = #"{"key":"g","modifiers":["^"]}"#
    let path = #"{"key":"⇥","modifiers":["^"]},"# + stroke
    let draft = try await imported([
      row("button", stroke, command: button),
      row("first", path),
      row(
        "second",
        scenario == "different" ? path.replacingOccurrences(of: "⇥", with: "j") : path,
        options: scenario == "timed" ? #""holdDuration":0.1,"# : "",
      ),
    ], bundle: #require(app.bundleIdentifier))
    try await verifyGlobalContinuation(app: app, draft: draft, scenario: scenario)
  }

  private func verifyGlobalContinuation(
    app: NSRunningApplication,
    draft: ConfigurationWriter.LegacyImport,
    scenario: String,
  ) async throws {
    var file = try #require(draft.document.file)
    let global = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: global,
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["button"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["button"]
    guard scenario == "duplicate" else {
      #expect(route == nil)
      return
    }

    let keys = try #require(route?.guardedIncomingPaths?.first)
    try #require(keys.count == 2)
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runWindow: { id, _, _ in captured.append(id) },
    )
    for (index, key) in (keys + [keys[1]]).enumerated() {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect((tap.deliver(type: event.type, event: event) == nil) == (index == 2))
      }
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(captured == ["button"])
  }
}
