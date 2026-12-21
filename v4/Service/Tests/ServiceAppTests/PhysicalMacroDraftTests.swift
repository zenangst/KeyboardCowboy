@testable import Configuration
import CoreGraphics
import Foundation
import IOKit.hidsystem
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
struct PhysicalMacroDraftTests {
  typealias Effect = PhysicalMacroDrafts.Effect
  let right = KeyboardTriggers.SavedShortcut(key: "q", modifiers: [.rightCommand])
  let left = KeyboardTriggers.SavedShortcut(key: "q", modifiers: [.leftCommand])
  let original = [MacroSession.Step.tap(.init(keyCode: 123, flags: 0))]
  let replacement = [MacroSession.Step.tap(.init(keyCode: 124, flags: 0))]
}

extension PhysicalMacroDraftTests {
  final class Fixture {
    var layout: KeyCodeSystem.Layout.ShortcutLookup
    var scope = MacroSession.Scope(bundleID: "example.one", generation: UUID())
    var target = WindowFocusTarget(id: 42, pid: 100, launchDate: Date(timeIntervalSince1970: 1000))
    var revision = 1
    var file = ConfigurationFile(configurations: [.init(id: "config", name: "", groups: [])])
    var available = true
    var observedScope: MacroSession.Scope
    var observedWindow = WindowFocusTarget(id: 42, pid: 100, launchDate: Date(timeIntervalSince1970: 1000))
    var frontmostPID: pid_t = 100
    var launched = Date(timeIntervalSince1970: 1000)
    var systemFocusedPID: pid_t = 100
    var focusAvailable = true
    var termination: PhysicalMacroDrafts.ProcessTermination?
    var permissions: PhysicalMacroDrafts.Permissions = [:]

    @MainActor init() throws {
      layout = try .current()
      observedScope = scope
    }

    func observeFocus() -> PhysicalMacroDrafts.FocusObservation? {
      guard focusAvailable else { return nil }

      return .init(
        scope: observedScope,
        frontmostPID: frontmostPID,
        launchDate: launched,
        systemFocusedPID: systemFocusedPID,
        focusedWindow: observedWindow,
      )
    }

    func switchApp(_ bundle: String) {
      scope = .init(bundleID: bundle, generation: UUID())
      observedScope = scope
    }

    @MainActor func makeDrafts() -> PhysicalMacroDrafts {
      PhysicalMacroDrafts(
        current: context,
        observeFocus: observeFocus,
        observedTermination: { self.termination },
        commandPermissions: { self.permissions },
      )
    }

    func reserve(_ keys: String, action: ConfigurationDocument.CommandRow.DockAction = .showDesktop) {
      let trigger = LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[\#(keys)]}}"#)
      let command = ConfigurationDocument.CommandRow(
        id: "command",
        name: "",
        isEnabled: true,
        kind: "dock",
        content: .dock(action, metadata: .init(id: "command")),
        legacyPayload: LegacyJSON(#"{"saved":true}"#),
      )
      file.configurations[0].groups = [.init(
        id: "group",
        name: "",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: [.init(
          id: "owner",
          name: "",
          isEnabled: true,
          commands: [command],
          trigger: trigger,
        )],
        rule: LegacyJSON(#"{"allowedBundleIdentifiers":["example.one"]}"#),
      )]
    }

    func call(_ target: String, enabled: Bool = true, delay: Double? = nil) -> ConfigurationDocument.CommandRow {
      .init(
        id: "call",
        name: "",
        isEnabled: true,
        kind: nil,
        content: .runWorkflow(.init(workflowID: target, meta: .init(delay: delay, id: "call", isEnabled: enabled))),
      )
    }

    func nest() {
      var rows = file.configurations[0].groups[0].workflows
      rows.append(.init(id: "middle", name: "", isEnabled: true, commands: [call("leaf")]))
      rows.append(.init(id: "leaf", name: "", isEnabled: true, commands: rows[0].commands))
      rows[0].commands = [call("middle"), call("missing", enabled: false)]
      file.configurations[0].groups[0].workflows = rows
    }

    func context() -> PhysicalMacroDrafts.Context? {
      available ? .init(scope: scope, target: target, revision: revision, file: file, layout: layout) : nil
    }
  }

  func recorded(_ fixture: Fixture, nested: Bool = false) throws -> (PhysicalMacroDrafts, MacroSession.Stroke) {
    fixture.reserve(#"{"key":"a"}"#)
    if nested { fixture.nest() }
    let drafts = fixture.makeDrafts()
    let stroke = try #require(KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode).signature(for: left))
    let id = try #require(drafts.stage(.record(.create), at: right))
    try #require(drafts.inject(.keyDown(stroke, repeating: false), into: id) == .appended)
    try #require(drafts.inject(.workflow("owner"), into: id) == .appended)
    try #require(drafts.inject(.stop, into: id) == .stopped)
    try #require(drafts.confirm(id))
    return (drafts, stroke)
  }

  func authorizeCommands(_ drafts: PhysicalMacroDrafts, _ id: UUID, _ fixture: Fixture) throws {
    let review = try #require(drafts.review(id))
    for command in review.commands { fixture.permissions[command] = UUID() }
  }

  func authorized(
    _ drafts: PhysicalMacroDrafts,
    _ fixture: Fixture,
    iterations: Int = 1,
  ) throws -> PhysicalMacroDrafts.Authorization {
    let id = try #require(drafts.planPlayback(at: right, iterations: iterations))
    try authorizeCommands(drafts, id, fixture)
    return try #require(drafts.authorize(id) { _ in true })
  }

  @Test(arguments: ["opaque", "invalid", "missingMode", "disabled"], [false, true])
  func `macro references cannot turn unresolved commands into injectable effects`(_ kind: String, nested: Bool) throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    if nested { fixture.nest() }
    fixture.file.configurations[0].userModes = LegacyJSON(#"[{"id":"other","name":"Same","isEnabled":true}]"#)
    let content: ConfigurationDocument.CommandRow.Content = switch kind {
    case "missingMode": .legacyUserMode(.disable, modeID: "missing", metadata: .init(id: "control"))
    case "invalid": .invalid("missing action")
    default: .unsupported
    }
    fixture.file.configurations[0].groups[0].workflows[nested ? 2 : 0].commands.append(
      .init(id: "control", name: "Same", isEnabled: kind != "disabled", kind: "builtInCommand", content: content),
    )
    let drafts = fixture.makeDrafts()
    let id = try #require(drafts.stage(.record(.create), at: right))
    #expect(drafts.inject(.workflow("owner"), into: id) == (kind == "disabled" ? .appended : .rejected))
    drafts.cancel(id)
    #expect((drafts.stage(.create([.workflow("owner")]), at: right) != nil) == (kind == "disabled"))
  }

  @Test func `a same-name mode cannot inherit an authorized nested macro step`() async throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.nest()
    fixture.file.configurations[0].userModes = LegacyJSON(#"[{"id":"first","name":"Work","isEnabled":false}]"#)
    fixture.file.configurations[0].groups[0].workflows[2].commands = [
      .init(
        id: "mode",
        name: "",
        isEnabled: true,
        kind: "builtInCommand",
        content: .legacyUserMode(.disable, modeID: "first", metadata: .init(id: "mode")),
      ),
    ]
    let drafts = fixture.makeDrafts()
    let id = try #require(drafts.stage(.create(original + [.workflow("owner")]), at: right))
    try #require(drafts.confirm(id))
    let grant = try authorized(drafts, fixture)
    fixture.file.configurations[0].userModes = LegacyJSON(#"[{"id":"second","name":"Work","isEnabled":false}]"#)
    let played = try await drafts.simulate(
      grant,
      wait: { _ in },
      perform: { _ in Issue.record("Stale effect"); return true },
    )
    #expect(!played)
    #expect(drafts.planPlayback(at: right) == nil)
  }

  @Test(arguments: ["all", "owner", "middle", "leaf", "shared", "previous"])
  func `macro approval cannot supply missing nested command permissions`(_ reason: String) throws {
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture, nested: true)
    if reason == "previous" {
      let previous = try authorized(drafts, fixture)
      drafts.cancel(previous.planID)
    }
    let id = try #require(drafts.planPlayback(at: right))
    let requests = try #require(drafts.review(id)?.commands)
    #expect(requests.count == 3)
    #expect(Set(requests.map(\.command.workflowID)) == ["owner", "middle", "leaf"])
    let shared = UUID()
    for request in requests where reason != "all" && reason != "previous" && request.command.workflowID != reason {
      fixture.permissions[request] = reason == "shared" ? shared : UUID()
    }
    #expect(drafts.authorize(id) { _ in true } == nil)
    #expect(drafts.review(id) == nil)
  }

  @Test func `separate grants for every enabled command permit only the reviewed simulation`() async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture, nested: true)
    let before = try fixture.file.encoded()
    let grant = try authorized(drafts, fixture)
    let leaf = try #require(fixture.permissions.keys.first { $0.command.workflowID == "leaf" })
    var effects = [Effect]()
    let completed = try await drafts.simulate(grant, wait: { _ in }, perform: {
      effects.append($0)
      return true
    })
    #expect(completed && effects == [.keyDown(nil, stroke), .keyUp(nil, stroke), .command(leaf)])
    let next = try #require(drafts.planPlayback(at: right))
    #expect(drafts.authorize(next) { _ in true } == nil)
    #expect(try fixture.file.encoded() == before)
  }

  @Test(arguments: ["complete", "revoke", "rotate", "caller", "edit", "focus", "destination", "cancel", "failure"])
  func `nested leaves run inline and revalidate before the next command`(_ change: String) async throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.nest()
    var rows = fixture.file.configurations[0].groups[0].workflows
    let action = rows[2].commands[0]
    rows[0].commands = [action, fixture.call("middle"), action]
    rows[1].commands = [fixture.call("leaf"), action, fixture.call("leaf")]
    rows[2].commands = [action, fixture.call("missing", enabled: false), action]
    fixture.file.configurations[0].groups[0].workflows = rows
    let drafts = fixture.makeDrafts()
    let save = try #require(drafts.stage(.create([.workflow("owner")] + original), at: right))
    try #require(drafts.confirm(save))
    let grant = try authorized(drafts, fixture)
    let next = try #require(fixture.permissions.keys.first { $0.command.workflowID == "leaf" && $0.command.index == 2 })
    let caller = try #require(fixture.permissions
      .keys
      .first { $0.command.workflowID == "middle" && $0.command.index == 0 })
    var trace = [String]()
    let completed = try await drafts.simulate(grant, wait: { _ in }, perform: { effect in
      switch effect {
      case .keyDown(nil, _): trace.append("down")
      case .keyUp(nil, _): trace.append("up")
      case .keyDown, .keyUp: return false
      case let .command(request):
        #expect(request.planID == grant.planID && fixture.permissions[request] != nil)
        trace.append("\(request.command.workflowID):\(request.command.index)")
      }
      guard trace.count == 2 else { return true }

      return apply(change, fixture: fixture, drafts: drafts, planID: grant.planID, requests: (next, caller))
    })
    #expect(completed == (change == "complete"))
    let order = ["owner:0", "leaf:0", "leaf:2", "middle:1", "leaf:0", "leaf:2", "owner:2", "down", "up"]
    #expect(trace == (completed ? order : Array(order.prefix(2))))
  }

  private func apply(
    _ change: String, fixture: Fixture, drafts: PhysicalMacroDrafts, planID: UUID,
    requests: (PhysicalMacroDrafts.CommandRequest, PhysicalMacroDrafts.CommandRequest),
  ) -> Bool {
    let (next, caller) = requests
    switch change {
    case "revoke": fixture.permissions[next] = nil
    case "rotate": fixture.permissions[next] = UUID()
    case "caller": fixture.permissions[caller] = nil
    case "edit": fixture.file.configurations[0].groups[0].workflows[2].commands[2].legacyPayload = nil
    case "focus": fixture.observedScope = .init(bundleID: fixture.scope.bundleID, generation: UUID())
    case "destination": fixture.observedWindow = fixture.target.replacingWindow(with: 43)
    case "cancel": drafts.cancel(planID)
    case "failure": return false
    default: break
    }
    return true
  }
}

extension PhysicalMacroDraftTests {
  func timedRecording(_ fixture: Fixture, parent: String?, child: String?) throws -> PhysicalMacroDrafts {
    func action(_ id: String, _ delay: Double) -> ConfigurationDocument.CommandRow {
      .init(
        id: id,
        name: "",
        isEnabled: true,
        kind: "dock",
        content: .dock(.showDesktop, metadata: .init(delay: delay, id: id)),
      )
    }
    fixture.reserve(#"{"key":"a"}"#)
    fixture.file.configurations[0].groups[0].workflows = [
      .init(id: "owner", name: "", isEnabled: true, commands: [
        action("first", 0), fixture.call("child", delay: 30), action("last", 40),
      ], execution: parent),
      .init(id: "child", name: "", isEnabled: true, commands: [
        action("a", 12.5), fixture.call("missing", enabled: false, delay: 99), action("b", 20),
      ], execution: child),
    ]
    let drafts = fixture.makeDrafts()
    let save = try #require(drafts.stage(.create([.workflow("owner")]), at: right))
    try #require(drafts.confirm(save))
    return drafts
  }
}
