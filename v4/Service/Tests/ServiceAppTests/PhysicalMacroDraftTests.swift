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
  private typealias Effect = PhysicalMacroDrafts.Effect
  private let right = KeyboardTriggers.SavedShortcut(key: "q", modifiers: [.rightCommand])
  private let left = KeyboardTriggers.SavedShortcut(key: "q", modifiers: [.leftCommand])
  private let original = [MacroSession.Step.tap(.init(keyCode: 123, flags: 0))]
  private let replacement = [MacroSession.Step.tap(.init(keyCode: 124, flags: 0))]

  private final class Fixture {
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
        focusedWindow: observedWindow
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
        commandPermissions: { self.permissions }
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
        legacyPayload: LegacyJSON(#"{"saved":true}"#)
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
          trigger: trigger
        )],
        rule: LegacyJSON(#"{"allowedBundleIdentifiers":["example.one"]}"#)
      )]
    }

    func call(_ target: String, enabled: Bool = true, delay: Double? = nil) -> ConfigurationDocument.CommandRow {
      .init(
        id: "call",
        name: "",
        isEnabled: true,
        kind: nil,
        content: .runWorkflow(.init(workflowID: target, meta: .init(delay: delay, id: "call", isEnabled: enabled)))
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

  private func recorded(_ fixture: Fixture, nested: Bool = false) throws -> (PhysicalMacroDrafts, MacroSession.Stroke) {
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

  private func authorizeCommands(_ drafts: PhysicalMacroDrafts, _ id: UUID, _ fixture: Fixture) throws {
    let review = try #require(drafts.review(id))
    for command in review.commands { fixture.permissions[command] = UUID() }
  }

  private func authorized(
    _ drafts: PhysicalMacroDrafts,
    _ fixture: Fixture,
    iterations: Int = 1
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
        content: .legacyUserMode(.disable, modeID: "first", metadata: .init(id: "mode"))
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
      perform: { _ in Issue.record("Stale effect"); return true }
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
    let caller = try #require(fixture.permissions.keys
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

      switch change {
      case "revoke": fixture.permissions[next] = nil
      case "rotate": fixture.permissions[next] = UUID()
      case "caller": fixture.permissions[caller] = nil
      case "edit": fixture.file.configurations[0].groups[0].workflows[2].commands[2].legacyPayload = nil
      case "focus": fixture.observedScope = .init(bundleID: fixture.scope.bundleID, generation: UUID())
      case "destination": fixture.observedWindow = fixture.target.replacingWindow(with: 43)
      case "cancel": drafts.cancel(grant.planID)
      case "failure": return false
      default: break
      }
      return true
    })
    #expect(completed == (change == "complete"))
    let order = ["owner:0", "leaf:0", "leaf:2", "middle:1", "leaf:0", "leaf:2", "owner:2", "down", "up"]
    #expect(trace == (completed ? order : Array(order.prefix(2))))
  }

  private func timedRecording(_ fixture: Fixture, parent: String?, child: String?) throws -> PhysicalMacroDrafts {
    func action(_ id: String, _ delay: Double) -> ConfigurationDocument.CommandRow {
      .init(
        id: id,
        name: "",
        isEnabled: true,
        kind: "dock",
        content: .dock(.showDesktop, metadata: .init(delay: delay, id: id))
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

  @Test(arguments: ["serial", "concurrent"], ["serial", "concurrent"])
  func `macro references force serial timing without overriding nested calls`(
    _ parent: String,
    _ child: String
  ) async throws {
    let fixture = try Fixture()
    let drafts = try timedRecording(fixture, parent: parent, child: child)
    let grant = try authorized(drafts, fixture, iterations: 2)
    var elapsed = Duration.zero
    var order = [String]()
    var times = [Duration]()
    let completed = try await drafts.simulate(grant, wait: { elapsed += $0 }, perform: { effect in
      guard case let .command(request) = effect else { return false }

      order.append(request.command.commandID)
      times.append(elapsed)
      return true
    })
    let a: Duration = child == "serial" ? .milliseconds(12.5) : .zero
    let b = a + (child == "serial" ? .milliseconds(20) : .zero)
    let last = b + .milliseconds(30)
    let cycle = last + .milliseconds(40) + .milliseconds(5)
    #expect(completed)
    #expect(order == ["first", "a", "b", "last", "first", "a", "b", "last"])
    #expect(times == [.zero, .zero, a, last, cycle, cycle, cycle + a, cycle + last])
    #expect(elapsed == cycle + cycle)
  }

  @Test(arguments: ["serial", "concurrent", "mixed"], ["complete", "cancel", "revoke"])
  func `keyboard macros space commands once while mixed macros use serial delays`(
    _ mode: String,
    _ change: String
  ) async throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    func keys(_ id: String, enabled: Bool = true) -> ConfigurationDocument.CommandRow {
      .init(
        id: id,
        name: "",
        isEnabled: enabled,
        kind: "keyboardCommand",
        content: .keyboardSequence(.init(
          keys: [.init(keyCode: 123), .init(keyCode: 124)],
          meta: .init(delay: 37, id: id)
        ))
      )
    }
    var row = fixture.file.configurations[0].groups[0].workflows[0]
    let mixed = mode == "mixed"
    row.execution = mixed ? "concurrent" : mode
    row.commands = [keys("first"), keys("off", enabled: false), mixed ? row.commands[0] : keys("second")]
    fixture.file.configurations[0].groups[0].workflows = [row]
    let drafts = fixture.makeDrafts()
    let save = try #require(drafts.stage(.create([.workflow("owner")]), at: right))
    try #require(drafts.confirm(save))
    let grant = try authorized(drafts, fixture)
    let next = try #require(fixture.permissions.keys.first { $0.command.index == 2 })
    #expect(fixture.permissions.count == 2)
    var waits = [Duration]()
    var order = [String]()
    var edges = [Effect]()
    let completed = try await drafts.simulate(grant, wait: { duration in
      waits.append(duration)
      if change == "cancel" { drafts.cancel(grant.planID) }
      if change == "revoke" { fixture.permissions[next] = nil }
    }, perform: { effect in
      switch effect {
      case let .command(request): order.append(request.command.commandID)
      case let .keyDown(.some(request), stroke):
        edges.append(effect)
        if stroke.keyCode == 123 { order.append(request.command.commandID) }
      case .keyUp: edges.append(effect)
      case .keyDown(nil, _): return false
      }
      #expect(waits.count == order.count - 1)
      return true
    })
    let first = Duration.milliseconds(mixed ? 37 : 5)
    #expect(completed == (change == "complete"))
    #expect(waits == (completed ? [first, .milliseconds(5)] : [first]))
    #expect(order == (completed ? ["first", mixed ? "command" : "second"] : ["first"]))
    let commands = fixture.permissions
      .keys
      .filter { $0.command.commandID == "first" || (completed && !mixed) }
      .sorted { $0.command.index < $1.command.index }
    let expected = commands.flatMap { request in
      [UInt16(123), 124].flatMap { code in
        let stroke = MacroSession.Stroke(keyCode: code, flags: 0)
        return [Effect.keyDown(request, stroke), .keyUp(request, stroke)]
      }
    }
    #expect(edges == expected)
    #expect(fixture.file.configurations[0].groups[0].workflows[0].execution == row.execution)
  }

  @Test func `an unresolved keyboard command rejects the entire recording before approval`() throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.nest()
    fixture.file.configurations[0].groups[0].workflows[2].commands.append(
      .init(id: "bad", name: "", isEnabled: true, kind: "keyboardCommand", content: .keyboardSequence(.init(
        layoutPlayback: .init(keys: [.init(label: "a"), .init(label: "🪐")], iterations: 2), meta: .init(id: "bad"),
      ))),
    )
    let drafts = fixture.makeDrafts()
    #expect(drafts.stage(.create(original + [.workflow("owner")]), at: right) == nil)
    #expect(drafts.planPlayback(at: right) == nil)
    #expect(fixture.permissions.isEmpty)
  }

  @Test(arguments: ["complete", "cancel", "revoke", "focus", "layout", "throw", "task"])
  func `nested keyboard iterations pin sides and finish an accepted pair before stopping`(
    _ change: String
  ) async throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.nest()
    fixture.file.configurations[0].groups[0].workflows[2].commands = [
      .init(id: "keys", name: "", isEnabled: true, kind: "keyboardCommand", content: .keyboardSequence(.init(
        layoutPlayback: .init(keys: [
          .init(label: "a", modifiers: [.command, .rightOption]),
          .init(label: "q", modifiers: [.rightCommand, .option])
        ], iterations: 2),
        meta: .init(id: "keys"),
      ))),
    ]
    let drafts = fixture.makeDrafts()
    let save = try #require(drafts.stage(.create([.workflow("owner")]), at: right))
    try #require(drafts.confirm(save))
    let plan = try #require(drafts.planPlayback(at: right))
    let review = try #require(drafts.review(plan))
    let leaf = try #require(review.commands.first { $0.command.workflowID == "leaf" })
    let flags: CGEventFlags = [.maskCommand, .maskAlternate, .maskNonCoalesced]
    let a = try MacroSession.Stroke(
      keyCode: UInt16(#require(fixture.layout.keyCode(for: "a"))),
      flags: flags.rawValue | UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERALTKEYMASK)
    )
    let q = try MacroSession.Stroke(
      keyCode: UInt16(#require(fixture.layout.keyCode(for: "q"))),
      flags: flags.rawValue | UInt64(NX_DEVICERCMDKEYMASK | NX_DEVICELALTKEYMASK)
    )
    let outputs = [a, q, a, q]
    #expect(review.keyboardOutputs[leaf.command] == outputs)
    #expect(review.layout == fixture.layout.fingerprint)
    try authorizeCommands(drafts, plan, fixture)
    let grant = try #require(drafts.authorize(plan) { _ in true })
    let other = try ["com.apple.keylayout.US", "com.apple.keylayout.French"]
      .map {
        try KeyCodeSystem.Layout(inputSourceID: $0).legacyShortcutLookup()
      }
      .first { $0.fingerprint != fixture.layout.fingerprint }
    let alternate = try #require(other)
    let task = Task { @MainActor in
      var effects = [Effect]()
      let completed: Bool
      do {
        completed = try await drafts.simulate(grant, wait: { _ in }, perform: { effect in
          effects.append(effect)
          if effects.count == 1 {
            switch change {
            case "cancel": drafts.cancel(plan)
            case "revoke": fixture.permissions[leaf] = nil
            case "focus": fixture.focusAvailable = false
            case "layout": fixture.layout = alternate
            case "throw": throw CancellationError()
            case "task": withUnsafeCurrentTask { $0?.cancel() }
            default: break
            }
          }
          return true
        })
      } catch is CancellationError {
        completed = false
      }
      #expect(completed == (change == "complete"))
      let expected = outputs.prefix(change == "complete" ? 4 : 1)
        .flatMap { [Effect.keyDown(leaf, $0), .keyUp(leaf, $0)] }
      #expect(effects == expected)
    }
    try await task.value
  }

  @Test(arguments: ["cancel", "revoke", "focus", "mode"], [12.5, 20, 30, 40])
  func `interruption during serial delays stops nested playback`(
    _ change: String,
    _ milliseconds: Double
  ) async throws {
    let fixture = try Fixture()
    let drafts = try timedRecording(fixture, parent: "concurrent", child: "serial")
    let grant = try authorized(drafts, fixture, iterations: 2)
    let caller = try #require(fixture.permissions.keys.first { $0.command.commandID == "call" })
    var order = [String]()
    var waits = [Duration]()
    let completed = try await drafts.simulate(grant, wait: { duration in
      waits.append(duration)
      guard duration == .milliseconds(milliseconds) else { return }

      switch change {
      case "cancel": drafts.cancel(grant.planID)
      case "revoke": fixture.permissions[caller] = nil
      case "focus": fixture.focusAvailable = false
      default: fixture.file.configurations[0].groups[0].workflows[1].execution = "concurrent"
      }
    }, perform: { effect in
      guard case let .command(request) = effect else { return false }

      order.append(request.command.commandID)
      return true
    })
    #expect(!completed)
    #expect(waits.last == .milliseconds(milliseconds))
    #expect(order == Array(["first", "a", "b", "last"].prefix(milliseconds == 12.5 ? 2 : milliseconds == 40 ? 4 : 3)))
  }

  @Test(arguments: ["owner", "middle", "leaf"], ["review", "before", "between"])
  func `changed command grants stop the entire plan`(_ workflow: String, _ when: String) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture, nested: true)
    let id = try #require(drafts.planPlayback(at: right))
    try authorizeCommands(drafts, id, fixture)
    let request = try #require(fixture.permissions.keys.first { $0.command.workflowID == workflow })
    let grant = drafts.authorize(id) { _ in
      if when == "review" { fixture.permissions[request] = UUID() }
      return true
    }
    if when == "review" {
      #expect(grant == nil)
      return
    }
    let authorization = try #require(grant)
    if when == "before" { fixture.permissions[request] = UUID() }
    var effects = [Effect]()
    let completed = try await drafts.simulate(
      authorization,
      wait: { _ in fixture.permissions[request] = nil },
      perform: {
        effects.append($0)
        return true
      }
    )
    #expect(!completed)
    #expect(effects == (when == "before" ? [] : [.keyDown(nil, stroke), .keyUp(nil, stroke)]))
    let replay = try await drafts.simulate(
      authorization,
      wait: { _ in },
      perform: { _ in Issue.record("Replayed"); return true }
    )
    #expect(!replay)
  }

  @Test(arguments: ["deny", "cancel", "focus", "window", "revision", "nested"])
  func `authorization requires a fresh explicit decision for the exact recording`(_ reason: String) throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture, nested: true)
    let id = try #require(drafts.planPlayback(at: right, iterations: Int.max))
    try authorizeCommands(drafts, id, fixture)
    let slot = try #require(KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode).signature(for: right))
    let fingerprint = try #require(fixture.file.macroWorkflowFingerprint("owner", in: fixture.scope.bundleID))
    var reviews = 0
    let grant = drafts.authorize(id) { review in
      reviews += 1
      #expect(review.stroke == slot && review.steps == [.tap(stroke), .workflow("owner")])
      #expect(review.iterations == 10 && review.references == ["owner": fingerprint])
      #expect(review.scope == fixture.scope && review.target == fixture.target)
      #expect(review.revision == fixture.revision && review.layout == fixture.layout.fingerprint)
      #expect(drafts.authorize(id) { _ in true } == nil)
      switch reason {
      case "cancel": drafts.cancel(id)
      case "focus": fixture.observedScope = .init(bundleID: fixture.scope.bundleID, generation: UUID())
      case "window": fixture.observedWindow = fixture.target.replacingWindow(with: 43)
      case "revision": fixture.revision += 1
      case "nested": fixture.file.configurations[0].groups[0].workflows[2].commands[0].legacyPayload = nil
      default: return false
      }
      return true
    }
    #expect(grant == nil && reviews == 1)
    #expect(drafts.authorize(id) { _ in true } == nil)
    if reason == "deny" || reason == "cancel" { #expect(drafts.planPlayback(at: right) != nil) }
  }

  @Test func `authorization cannot transfer to another session or identical replacement`() async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let (other, _) = try recorded(fixture)
    let first = try authorized(drafts, fixture)
    let second = try authorized(other, fixture)
    func rejected(_ session: PhysicalMacroDrafts, _ grant: PhysicalMacroDrafts.Authorization) async throws {
      let played = try await session.simulate(
        grant,
        wait: { _ in Issue.record("Unexpected wait") },
        perform: { _ in Issue.record("Transferred authorization"); return true }
      )
      #expect(!played)
    }
    try await rejected(other, first)
    #expect(drafts.authorize(first.planID) { _ in true } == nil)
    drafts.cancel(first.planID)
    let replacement = try #require(drafts.stage(.replace([.tap(stroke), .workflow("owner")]), at: right))
    try #require(drafts.confirm(replacement))
    let plan = try #require(drafts.planPlayback(at: right))
    try await rejected(drafts, first)
    try authorizeCommands(drafts, plan, fixture)
    let fresh = try #require(drafts.authorize(plan) { $0.recordingID == replacement })
    try await rejected(drafts, first)
    try await rejected(drafts, second)
    var count = 0
    let completed = try await drafts.simulate(fresh, wait: { _ in }, perform: { _ in
      count += 1
      try await rejected(drafts, fresh)
      return true
    })
    #expect(completed && count == 3)
    try await rejected(drafts, fresh)
  }

  @Test func `failed effects consume authorization before suspension`() async throws {
    enum Failure: Error { case injected }
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture)
    let grant = try authorized(drafts, fixture)
    do {
      _ = try await drafts.simulate(grant, wait: { _ in }, perform: { _ in throw Failure.injected })
      Issue.record("Expected injected failure")
    } catch Failure.injected {}
    let replay = try await drafts.simulate(
      grant,
      wait: { _ in },
      perform: { _ in Issue.record("Replayed"); return true }
    )
    #expect(!replay)
    let key = try #require(drafts.outstandingKey)
    #expect(drafts.planPlayback(at: right) == nil)
    let released = try await drafts.retryRelease(key.id) { $0 == .keyUp(nil, key.stroke) }
    #expect(released)
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test(arguments: ["reject", "throw", "cancel", "task"], [false, true])
  func `failed releases retain one key until explicit cleanup`(_ failure: String, keyboard: Bool) async throws {
    enum Failure: Error { case release }
    let fixture = try Fixture()
    let drafts = fixture.makeDrafts()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.file.configurations[0].groups[0].workflows[0].commands = [
      .init(
        id: "keys",
        name: "",
        isEnabled: true,
        kind: "keyboardCommand",
        content: .keyboardSequence(.init(
          keys: [.init(keyCode: 123, modifiers: [.shift]), .init(keyCode: 124)],
          meta: .init(id: "keys")
        ))
      ),
    ]
    let direct = try #require(KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode).signature(for: left))
    let steps: [MacroSession.Step] = keyboard ? [.workflow("owner")] : [.tap(direct), .workflow("owner")]
    let save = try #require(drafts.stage(.create(steps), at: right))
    try #require(drafts.confirm(save))
    let grant = try authorized(drafts, fixture, iterations: 2)
    let request = keyboard ? fixture.permissions.keys.first : nil
    let stroke = keyboard ? MacroSession.Stroke(keyCode: 123, flags: CGEventFlags.maskShift.rawValue) : direct
    let task = Task { @MainActor in
      var edges = [Effect]()
      do {
        let completed = try await drafts
          .simulate(grant, wait: { _ in Issue.record("Advanced after release failure") }) { edge in
            edges.append(edge)
            if case .keyDown = edge { return true }
            let owner = try #require(drafts.outstandingKey)
            if failure == "cancel" { drafts.cancel(grant.planID) }
            if failure == "task" { withUnsafeCurrentTask { $0?.cancel() } }
            #expect(drafts.planPlayback(at: right) == nil)
            let duplicate = try await drafts
              .retryRelease(owner.id) { _ in Issue.record("Concurrent release"); return true }
            #expect(!duplicate)
            if failure == "throw" { throw Failure.release }
            return false
          }
        #expect(!completed && failure != "throw")
      } catch Failure.release { #expect(failure == "throw") }
      #expect(edges == [.keyDown(request, stroke), .keyUp(request, stroke)])
    }
    try await task.value
    let key = try #require(drafts.outstandingKey)
    #expect(key.request == request && key.stroke == stroke && key.target == fixture.target && key.scope == fixture
      .scope)
    drafts.cancel(grant.planID)
    fixture.permissions.removeAll()
    #expect(drafts.stage(.delete, at: right) == nil)
    #expect(drafts.planPlayback(at: right) == nil)
    let refused = try await drafts.retryRelease(key.id) { _ in false }
    #expect(!refused && drafts.outstandingKey?.id == key.id)
    let recovered = try await drafts.retryRelease(key.id) { edge in
      #expect(edge == .keyUp(request, stroke))
      let duplicate = try await drafts.retryRelease(key.id) { _ in Issue.record("Reentrant release"); return true }
      #expect(!duplicate)
      return true
    }
    #expect(recovered && drafts.outstandingKey == nil)
    let replay = try await drafts.retryRelease(key.id) { _ in Issue.record("Duplicate cleanup"); return true }
    #expect(!replay)
    let resumed = try await drafts.simulate(
      grant,
      wait: { _ in },
      perform: { _ in Issue.record("Resumed"); return true }
    )
    #expect(!resumed)
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test(arguments: ["unknown", "pid", "launch", "generation", "wrongID", "stillRunning", "terminated", "reusedPID"])
  func `only confirmed original process exit retires a failed release without another edge`(
    _ change: String
  ) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let grant = try authorized(drafts, fixture)
    let origin = fixture.target
    let launch = fixture.launched
    let scope = fixture.scope
    let completed = try await drafts.simulate(grant, wait: { _ in Issue.record("Advanced") }) { edge in
      if case .keyDown = edge { return true }
      fixture.focusAvailable = false
      fixture.termination = .init(scope: scope, pid: origin.pid, launchDate: launch)
      let held = try #require(drafts.outstandingKey)
      #expect(!drafts.retireTerminatedKey(held.id))
      return false
    }
    #expect(!completed)
    let key = try #require(drafts.outstandingKey)
    fixture.permissions.removeAll()
    if change == "unknown" { fixture.termination = nil }
    if change == "pid" { fixture.termination = .init(scope: scope, pid: origin.pid + 1, launchDate: launch) }
    if change == "launch" { fixture.termination = .init(
      scope: scope,
      pid: origin.pid,
      launchDate: launch.addingTimeInterval(1)
    ) }
    if change == "generation" {
      fixture.termination = .init(
        scope: .init(bundleID: scope.bundleID, generation: UUID()),
        pid: origin.pid,
        launchDate: launch
      )
    }
    if change == "stillRunning" {
      fixture.focusAvailable = true
      fixture.observedWindow = origin.replacingWindow(with: 43)
    }
    if change == "reusedPID" {
      fixture.switchApp(scope.bundleID)
      fixture.launched.addTimeInterval(1)
      fixture.target = .init(id: origin.id, pid: origin.pid, launchDate: fixture.launched)
      fixture.observedWindow = fixture.target
      fixture.focusAvailable = true
    }
    let terminal = change == "terminated" || change == "reusedPID"
    #expect(drafts.retireTerminatedKey(change == "wrongID" ? UUID() : key.id) == terminal)
    #expect(drafts.outstandingKey?.id == (terminal ? nil : key.id))
    if terminal {
      #expect(!drafts.retireTerminatedKey(key.id))
      let retry = try await drafts.retryRelease(key.id) { _ in Issue.record("Retargeted release"); return true }
      #expect(!retry)
      let replay = try await drafts.simulate(
        grant,
        wait: { _ in },
        perform: { _ in Issue.record("Replayed"); return true }
      )
      #expect(!replay)
      if change == "reusedPID" {
        #expect(drafts.planPlayback(at: right) == nil)
        #expect(drafts.stage(.replace([.tap(stroke)]), at: right) != nil)
      }
    }
  }

  @Test(arguments: ["window", "process", "generation", "focus", "missing", "wrongID"])
  func `release recovery never retargets an outstanding key`(_ change: String) async throws {
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture)
    let grant = try authorized(drafts, fixture)
    let completed = try await drafts.simulate(grant, wait: { _ in }) {
      if case .keyDown = $0 { return true }
      return false
    }
    #expect(!completed)
    let key = try #require(drafts.outstandingKey)
    var id = key.id
    switch change {
    case "window":
      fixture.target = fixture.target.replacingWindow(with: 43)
      fixture.observedWindow = fixture.target
    case "process":
      fixture.launched.addTimeInterval(1)
      fixture.target = .init(id: fixture.target.id, pid: fixture.target.pid, launchDate: fixture.launched)
      fixture.observedWindow = fixture.target
    case "generation": fixture.switchApp("example.one")
    case "focus": fixture.systemFocusedPID += 1
    case "missing": fixture.available = false
    default: id = UUID()
    }
    let recovered = try await drafts.retryRelease(id) { _ in Issue.record("Retargeted release"); return true }
    #expect(!recovered && drafts.outstandingKey?.id == key.id)
  }

  @Test(arguments: ["command", "trigger", "missing", "cycle", "self", "duplicate", "disabled", "scope"])
  func `nested changes invalidate the parent before any injected effect`(_ edit: String) async throws {
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture, nested: true)
    let plan = try authorized(drafts, fixture)
    let before = fixture.file
    var rows = before.configurations[0].groups[0].workflows
    switch edit {
    case "command": rows[2].commands[0].legacyPayload = LegacyJSON(#"{"saved":false}"#)
    case "trigger": rows[2].trigger = LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"b"}]}}"#)
    case "missing": rows.removeLast()
    case "cycle": rows[2].commands = [fixture.call("owner")]
    case "self": rows[2].commands = [fixture.call("leaf")]
    case "duplicate": rows.append(rows[2])
    case "disabled": rows[2].isEnabled = false
    default: rows[2].keyboardActivation = .init(keyCode: 0, modifiers: [.option], bundleIdentifier: "example.other")
    }
    fixture.file.configurations[0].groups[0].workflows = rows
    let changed = fixture.file.macroWorkflowFingerprint("owner", in: fixture.scope.bundleID)
    #expect((changed != nil) == (edit == "command" || edit == "trigger"))
    #expect(changed != before.macroWorkflowFingerprint("owner", in: fixture.scope.bundleID))
    let played = try await drafts.simulate(
      plan,
      wait: { _ in Issue.record("Unexpected delay") },
      perform: { _ in Issue.record("Stale nested effect"); return true }
    )
    #expect(!played)
    #expect(drafts.planPlayback(at: right) == nil)
    if changed == nil { #expect(drafts.stage(.replace([.workflow("owner")]), at: right) == nil) }
    fixture.file = before
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test func `nested fingerprints allow shared children within execution limits`() throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.nest()
    func fingerprint() -> Data? {
      fixture.file.macroWorkflowFingerprint("owner", in: fixture.scope.bundleID)
    }
    var rows = fixture.file.configurations[0].groups[0].workflows
    rows[0].commands = Array(repeating: fixture.call("middle"), count: 128)
    fixture.file.configurations[0].groups[0].workflows = rows
    #expect(fingerprint() != nil)
    fixture.file.configurations[0].groups[0].workflows[0].commands.append(fixture.call("leaf"))
    #expect(fingerprint() == nil)
    rows[0].commands = [fixture.call("middle")]
    for index in 3 ... 16 {
      rows.append(.init(id: "child\(index)", name: "", isEnabled: true, commands: rows[index - 1].commands))
      rows[index - 1].commands = [fixture.call("child\(index)")]
      fixture.file.configurations[0].groups[0].workflows = rows
      #expect((fingerprint() != nil) == (index < 16))
    }
  }

  @Test(arguments: ["command", "archive", "trigger", "activation"], [false, true])
  func `same ID edits reject plans before the first injected tap`(_ edit: String, staged: Bool) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    if staged {
      let replace = try #require(drafts.stage(.replace([.tap(stroke), .workflow("owner")]), at: right))
      try #require(drafts.confirm(replace))
    }
    let plan = try authorized(drafts, fixture)
    let before = fixture.file
    switch edit {
    case "command": fixture.reserve(#"{"key":"a"}"#, action: .missionControl)
    case "archive": fixture.file.configurations[0].groups[0].workflows[0].commands[0]
      .legacyPayload = LegacyJSON(#"{"saved":false}"#)
    case "trigger": fixture.reserve(#"{"key":"a","modifiers":["r@"]}"#)
    default: fixture.file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(
        keyCode: 0,
        modifiers: [.option]
      )
    }
    #expect(fixture.revision == 1)
    #expect(fixture.file.macroWorkflowFingerprint("owner", in: fixture.scope.bundleID) != nil)
    let played = try await drafts.simulate(
      plan,
      wait: { _ in Issue.record("Unexpected delay") },
      perform: { _ in Issue.record("Stale effect"); return true }
    )
    #expect(!played)
    #expect(drafts.planPlayback(at: right) == nil)
    fixture.file = before
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test(arguments: [false, true])
  func `recording never refreshes a changed workflow fingerprint`(_ repeated: Bool) throws {
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture)
    let id = try #require(drafts.stage(.record(.replace), at: right))
    try #require(drafts.inject(.workflow("owner"), into: id) == .appended)
    fixture.reserve(#"{"key":"a"}"#, action: .missionControl)
    if repeated {
      #expect(drafts.inject(.workflow("owner"), into: id) == .rejected)
    } else {
      #expect(drafts.inject(.stop, into: id) == .stopped)
    }
    #expect(!drafts.confirm(id))
    #expect(drafts.planPlayback(at: right) == nil)
    fixture.reserve(#"{"key":"a"}"#)
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test(arguments: [Int.min, 3, Int.max])
  func `one shot simulation preserves physical order and bounds repetitions`(_ count: Int) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let before = try fixture.file.encoded()
    #expect(drafts.planPlayback(at: left) == nil)
    let plan = try authorized(drafts, fixture, iterations: count)
    #expect(drafts.stage(.delete, at: right) == nil)
    let command = try #require(fixture.permissions.keys.first)
    var effects = [Effect]()
    var waits = [Duration]()
    let completed = try await drafts.simulate(plan, wait: { waits.append($0) }, perform: {
      effects.append($0)
      return true
    })
    let repetitions = count == Int.min ? 1 : count == Int.max ? 10 : 3
    #expect(completed)
    #expect(effects == Array(
      repeating: [Effect.keyDown(nil, stroke), .keyUp(nil, stroke), .command(command)],
      count: repetitions
    ).flatMap { $0 })
    #expect(waits == Array(repeating: .milliseconds(5), count: repetitions * 2))
    let reused = try await drafts.simulate(
      plan,
      wait: { _ in },
      perform: { _ in Issue.record("Reused plan"); return true }
    )
    #expect(!reused)
    #expect(try fixture.file.encoded() == before)
  }

  @Test(
    arguments: [
      "revision",
      "app",
      "generation",
      "missing",
      "reserved",
      "removed",
      "scope",
      "disabled",
      "ambiguous",
      "command",
      "trigger",
      "cancel",
      "pid",
      "relaunch",
      "window",
      "undated"
    ],
    [false, true]
  )
  func `stale playback stops before the next effect`(_ reason: String, during: Bool) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let plan = try authorized(drafts, fixture, iterations: 2)
    let origin = fixture.scope
    let target = fixture.target
    func invalidate() {
      switch reason {
      case "pid": fixture.target = .init(id: target.id, pid: target.pid + 1, launchDate: target.launchDate)
      case "relaunch": fixture.target = .init(
          id: target.id,
          pid: target.pid,
          launchDate: Date(timeIntervalSince1970: 1001)
        )
      case "window": fixture.target = target.replacingWindow(with: 43)
      case "undated": fixture.target = .init(id: target.id, pid: target.pid, launchDate: nil)
      case "revision": fixture.revision += 1
      case "app": fixture.scope = .init(bundleID: "example.two", generation: fixture.scope.generation)
      case "generation": fixture.scope = .init(bundleID: "example.one", generation: UUID())
      case "missing": fixture.available = false
      case "reserved": fixture.reserve(#"{"key":"q","modifiers":["r@"]}"#)
      case "command": fixture.reserve(#"{"key":"a"}"#, action: .missionControl)
      case "trigger": fixture.reserve(#"{"key":"b"}"#)
      case "removed": fixture.file.configurations[0].groups = []
      case "scope": fixture.file.configurations[0].groups[0]
        .rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.two"]}"#)
      case "disabled": fixture.file.configurations[0].groups[0].workflows[0].isEnabled = false
      case "ambiguous": fixture.file.configurations[0].groups += fixture.file.configurations[0].groups
      default: drafts.cancel(plan.planID)
      }
    }
    if !during { invalidate() }
    var effects = [Effect]()
    let completed = try await drafts.simulate(plan, wait: { _ in invalidate() }, perform: {
      effects.append($0)
      return true
    })
    #expect(!completed)
    #expect(effects == (during ? [.keyDown(nil, stroke), .keyUp(nil, stroke)] : []))
    if reason != "cancel" { #expect(drafts.planPlayback(at: right) == nil) }
    fixture.available = true
    fixture.revision = 1
    fixture.scope = origin
    fixture.target = target
    fixture.reserve(#"{"key":"a"}"#)
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test(arguments: ["missing", "bundle", "pid", "launch", "system", "window", "owner", "generation"], [false, true])
  func `independent focus disagreement blocks playback despite unchanged context`(
    _ reason: String,
    during: Bool
  ) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let plan = try authorized(drafts, fixture, iterations: 2)
    func disagree() {
      switch reason {
      case "missing": fixture.focusAvailable = false
      case "bundle": fixture.observedScope = .init(bundleID: "example.other", generation: fixture.scope.generation)
      case "pid": fixture.frontmostPID += 1
      case "launch": fixture.launched.addTimeInterval(1)
      case "system": fixture.systemFocusedPID += 1
      case "window": fixture.observedWindow = fixture.target.replacingWindow(with: 43)
      case "owner": fixture.observedWindow = .init(id: fixture.target.id, pid: 101, launchDate: fixture.launched)
      default: fixture.observedScope = .init(bundleID: fixture.scope.bundleID, generation: UUID())
      }
    }
    if !during { disagree() }
    var effects = [Effect]()
    let played = try await drafts.simulate(plan, wait: { _ in disagree() }, perform: {
      effects.append($0)
      return true
    })
    #expect(!played)
    #expect(effects == (during ? [.keyDown(nil, stroke), .keyUp(nil, stroke)] : []))
    #expect(drafts.planPlayback(at: right) == nil)
    #expect(drafts.stage(.delete, at: right) == nil)
  }

  @Test func `focus transition while reading context invalidates confirmation`() throws {
    let fixture = try Fixture()
    var transition = false
    let drafts = PhysicalMacroDrafts(current: {
      let snapshot = fixture.context()
      if transition { fixture.observedScope = .init(bundleID: fixture.scope.bundleID, generation: UUID()) }
      return snapshot
    }, observeFocus: fixture.observeFocus)
    let id = try #require(drafts.stage(.create(original), at: right))
    transition = true
    #expect(!drafts.confirm(id))
    transition = false
    fixture.observedScope = fixture.scope
    #expect(drafts.stage(.create(original), at: right) != nil)
  }

  @Test func `incomplete targets and window changes cannot save or retarget a recording`() throws {
    let fixture = try Fixture()
    let drafts = fixture.makeDrafts()
    let origin = fixture.target
    for invalid in [
      origin.replacingWindow(with: 0),
      .init(id: origin.id, pid: 0, launchDate: origin.launchDate),
      .init(id: origin.id, pid: origin.pid, launchDate: nil)
    ] {
      fixture.target = invalid
      #expect(drafts.stage(.create(original), at: right) == nil)
    }
    fixture.target = origin
    let save = try #require(drafts.stage(.create(original), at: right))
    try #require(drafts.confirm(save))
    let replace = try #require(drafts.stage(.replace(replacement), at: right))
    fixture.target = origin.replacingWindow(with: 43)
    #expect(!drafts.confirm(replace))
    #expect(drafts.planPlayback(at: right) == nil)
    fixture.target = origin
    fixture.switchApp("example.one")
    #expect(drafts.planPlayback(at: right) == nil)
    let key = try #require(KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode).signature(for: right))
    #expect(drafts.steps(for: key) == original)
  }

  @Test(arguments: ["complete", "cancel", "task", "focus", "revoke", "throw"], [UInt16(36), UInt16(53)])
  func `direct special taps release the exact sided key before stopping`(_ change: String, code: UInt16) async throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    let drafts = fixture.makeDrafts()
    let flags: CGEventFlags = [.maskCommand, .maskAlternate, .maskNonCoalesced]
    let stroke = MacroSession.Stroke(
      keyCode: code,
      flags: flags.rawValue | UInt64(NX_DEVICERCMDKEYMASK | NX_DEVICELALTKEYMASK)
    )
    let id = try #require(drafts.stage(.record(.create), at: right))
    try #require(drafts.inject(.keyDown(stroke, repeating: false), into: id) == .appended)
    try #require(drafts.inject(.keyUp(stroke), into: id) == .ignored)
    try #require(drafts.inject(.workflow("owner"), into: id) == .appended)
    try #require(drafts.inject(.stop, into: id) == .stopped)
    try #require(drafts.confirm(id))
    let grant = try authorized(drafts, fixture)
    let command = try #require(fixture.permissions.keys.first)
    let task = Task { @MainActor in
      var effects = [Effect]()
      var waits = [Duration]()
      let completed: Bool
      do {
        completed = try await drafts.simulate(grant, wait: { waits.append($0) }, perform: { effect in
          effects.append(effect)
          if case .command = effect { return true }
          #expect(waits == [.milliseconds(25)])
          if case .keyDown = effect {
            switch change {
            case "cancel": drafts.cancel(grant.planID)
            case "task": withUnsafeCurrentTask { $0?.cancel() }
            case "focus": fixture.observedWindow = fixture.target.replacingWindow(with: 43)
            case "revoke": fixture.permissions[command] = nil
            case "throw": throw CancellationError()
            default: break
            }
          }
          return true
        })
      } catch is CancellationError {
        completed = false
      }
      let pair: [Effect] = [.keyDown(nil, stroke), .keyUp(nil, stroke)]
      #expect(completed == (change == "complete"))
      #expect(effects == (completed ? pair + [.command(command)] : pair))
      #expect(waits == (completed ? [.milliseconds(25), .milliseconds(5), .milliseconds(5)] : [.milliseconds(25)]))
    }
    try await task.value
  }

  @Test(arguments: [false, true])
  func `destination changes during special delay or effect stop the plan`(_ duringEffect: Bool) async throws {
    let fixture = try Fixture()
    let drafts = fixture.makeDrafts()
    let escape = MacroSession.Stroke(keyCode: 53, flags: 0)
    let save = try #require(drafts.stage(.create([.tap(escape)] + original), at: right))
    try #require(drafts.confirm(save))
    let plan = try authorized(drafts, fixture)
    var effects = [Effect]()
    let played = try await drafts.simulate(plan, wait: { delay in
      #expect(delay == .milliseconds(25))
      if !duringEffect { fixture.target = fixture.target.replacingWindow(with: 43) }
    }, perform: { step in
      effects.append(step)
      fixture.target = fixture.target.replacingWindow(with: 43)
      return true
    })
    #expect(!played)
    #expect(effects == (duringEffect ? [.keyDown(nil, escape), .keyUp(nil, escape)] : []))
  }

  @Test func `special key delay cancellation and failed effects never advance playback`() async throws {
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture)
    let escape = MacroSession.Stroke(keyCode: 53, flags: 0)
    let replacement = try #require(drafts.stage(.replace([.tap(escape), .workflow("owner")]), at: right))
    try #require(drafts.confirm(replacement))
    let plan = try authorized(drafts, fixture)
    let task = Task { @MainActor in
      try await drafts.simulate(plan, wait: { delay in
        #expect(delay == .milliseconds(25))
        withUnsafeCurrentTask { $0?.cancel() }
      }, perform: { _ in Issue.record("Cancelled tap"); return true })
    }
    #expect(try await task.value == false)
    let retry = try authorized(drafts, fixture)
    var effects = [Effect]()
    let completed = try await drafts.simulate(retry, wait: { _ in }, perform: {
      effects.append($0)
      return false
    })
    #expect(!completed && effects == [.keyDown(nil, escape)])
    let delete = try #require(drafts.stage(.delete, at: right))
    try #require(drafts.confirm(delete))
    #expect(drafts.planPlayback(at: right) == nil)
  }

  @Test func `injected recording stops without saving and replaces only after confirmation`() throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    let before = try fixture.file.encoded()
    let drafts = fixture.makeDrafts()
    let compiler = KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode)
    let r = try #require(compiler.signature(for: right))
    let l = try #require(compiler.signature(for: left))
    #expect(drafts.stage(.record(.replace), at: right) == nil)
    let id = try #require(drafts.stage(.record(.create), at: right))
    #expect(drafts.stage(.record(.create), at: left) == nil)
    #expect(drafts.inject(.keyDown(l, repeating: false), into: id) == .appended)
    #expect(drafts.inject(.keyDown(r, repeating: true), into: id) == .ignored)
    #expect(drafts.inject(.keyUp(l), into: id) == .ignored)
    #expect(drafts.inject(.workflow("owner"), into: id) == .appended)
    #expect(!drafts.confirm(id))
    #expect(drafts.inject(.keyDown(r, repeating: false), into: id) == .stopped)
    #expect(drafts.inject(.workflow("owner"), into: id) == .rejected)
    #expect(drafts.steps(for: r) == nil)
    #expect(drafts.confirm(id))
    let saved: [MacroSession.Step] = [.tap(l), .workflow("owner")]
    #expect(drafts.steps(for: r) == saved)
    #expect(drafts.stage(.record(.create), at: right) == nil)
    let empty = try #require(drafts.stage(.record(.replace), at: right))
    #expect(drafts.inject(.stop, into: empty) == .stopped)
    #expect(!drafts.confirm(empty))
    let cancel = try #require(drafts.stage(.record(.replace), at: right))
    #expect(drafts.inject(.workflow("owner"), into: cancel) == .appended)
    drafts.cancel(cancel)
    let replace = try #require(drafts.stage(.record(.replace), at: right))
    #expect(drafts.inject(.stop, into: cancel) == .rejected)
    #expect(drafts.inject(.workflow("owner"), into: replace) == .appended)
    #expect(drafts.inject(.stop, into: replace) == .stopped)
    #expect(drafts.steps(for: r) == saved)
    #expect(drafts.confirm(replace))
    #expect(!drafts.confirm(replace))
    #expect(drafts.steps(for: r) == [.workflow("owner")])
    #expect(try fixture.file.encoded() == before)
  }

  @Test(arguments: [
    "revision",
    "generation",
    "app",
    "missing",
    "unknown",
    "ambiguous",
    "disabled",
    "scope",
    "reserved",
    "afterStop",
    "removed"
  ])
  func `invalid injected input discards the whole replacement`(_ reason: String) throws {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    let drafts = fixture.makeDrafts()
    let r = try #require(KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode).signature(for: right))
    let initial = try #require(drafts.stage(.create(original), at: right))
    #expect(drafts.confirm(initial))
    let id = try #require(drafts.stage(.record(.replace), at: right))
    #expect(drafts.inject(.workflow("owner"), into: id) == .appended)
    let scope = fixture.scope
    switch reason {
    case "revision": fixture.revision += 1
    case "generation": fixture.scope = .init(bundleID: scope.bundleID, generation: UUID())
    case "app": fixture.scope = .init(bundleID: "example.two", generation: scope.generation)
    case "missing": fixture.available = false
    case "ambiguous": fixture.file.configurations[0].groups += fixture.file.configurations[0].groups
    case "disabled": fixture.file.configurations[0].groups[0].workflows[0].isEnabled = false
    case "scope": fixture.file.configurations[0].groups[0]
      .rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.two"]}"#)
    case "removed":
      #expect(drafts.inject(.stop, into: id) == .stopped)
      fixture.file.configurations[0].groups = []
    case "reserved", "afterStop":
      #expect(drafts.inject(.stop, into: id) == .stopped)
      if reason == "reserved" { fixture.reserve(#"{"key":"q","modifiers":["r@"]}"#) }
      else { fixture.revision += 1 }
    default: break
    }
    #expect(drafts.inject(.workflow(reason == "unknown" ? "missing" : "owner"), into: id) == .rejected)
    #expect(!drafts.confirm(id))
    fixture.scope = scope
    fixture.available = true
    fixture.reserve(#"{"key":"a"}"#)
    #expect(drafts.steps(for: r) == original)
    #expect(drafts.stage(.record(.replace), at: right) != nil)
  }

  @Test func `physical slots isolate app and modifier sides and require explicit changes`() throws {
    let fixture = try Fixture()
    let drafts = fixture.makeDrafts()
    let compiler = KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode)
    let r = try #require(compiler.signature(for: right))
    let l = try #require(compiler.signature(for: left))
    #expect(drafts.stage(.replace(original), at: right) == nil)
    #expect(drafts.stage(.delete, at: right) == nil)
    #expect(drafts.stage(.create([]), at: right) == nil)
    #expect(drafts.stage(.create([.tap(r)]), at: right) == nil)
    let first = try #require(drafts.stage(.create(original), at: right))
    #expect(drafts.steps(for: r) == nil)
    #expect(drafts.confirm(first))
    #expect(!drafts.confirm(first))
    #expect(drafts.stage(.create(replacement), at: right) == nil)
    let other = try #require(drafts.stage(.create([.tap(r)]), at: left))
    #expect(drafts.confirm(other))
    let replace = try #require(drafts.stage(.replace(replacement), at: right))
    #expect(drafts.steps(for: r) == original)
    #expect(!drafts.confirm(first))
    #expect(drafts.confirm(replace))
    #expect(drafts.steps(for: r) == replacement)
    fixture.switchApp("example.two")
    #expect(drafts.steps(for: r) == nil)
    let second = try #require(drafts.stage(.create(original), at: right))
    #expect(drafts.confirm(second))
    fixture.switchApp("example.one")
    let cancel = try #require(drafts.stage(.delete, at: right))
    drafts.cancel(cancel)
    #expect(drafts.steps(for: r) == replacement)
    let delete = try #require(drafts.stage(.delete, at: right))
    drafts.cancel(cancel)
    #expect(!drafts.confirm(cancel))
    #expect(drafts.confirm(delete))
    #expect(drafts.steps(for: r) == nil && drafts.steps(for: l) == [.tap(r)])
    fixture.switchApp("example.two")
    #expect(drafts.steps(for: r) == original)
  }

  @Test(arguments: ["revision", "generation", "app", "missing", "reservation"], [false, true])
  func `stale confirmation never replaces or removes the previous draft`(_ reason: String, deleting: Bool) throws {
    let fixture = try Fixture()
    let drafts = fixture.makeDrafts()
    let key = try #require(KeyboardTriggers.Compiler(lookup: fixture.layout.triggerKeyCode).signature(for: right))
    let initial = try #require(drafts.stage(.create(original), at: right))
    #expect(drafts.confirm(initial))
    let id = try #require(drafts.stage(deleting ? .delete : .replace(replacement), at: right))
    switch reason {
    case "revision": fixture.revision += 1
    case "generation": fixture.scope = .init(bundleID: "example.one", generation: UUID())
    case "app": fixture.scope = .init(bundleID: "example.two", generation: fixture.scope.generation)
    case "missing": fixture.available = false
    default: fixture.reserve(#"{"key":"q","modifiers":["r@"]}"#)
    }
    #expect(!drafts.confirm(id))
    fixture.available = true
    fixture.switchApp("example.one")
    fixture.file.configurations[0].groups = []
    #expect(!drafts.confirm(id))
    #expect(drafts.steps(for: key) == original)
    #expect(drafts.stage(.delete, at: right) != nil)
  }

  @Test(arguments: [
    #"{"key":"q","modifiers":["r@"]}"#,
    #"{"key":"q","modifiers":["r@"]},{"key":"a"}"#,
    #"{"key":"a"},{"key":"q","modifiers":["r@"]}"#,
    #"{"key":"a"},{"key":"any"}"#,
    #"{"key":"unresolved fixture"}"#
  ])
  func `scoped reservations and unresolved claims fail closed`(_ keys: String) throws {
    let fixture = try Fixture()
    fixture.reserve(keys)
    let before = try fixture.file.encoded()
    let drafts = fixture.makeDrafts()
    #expect(drafts.stage(.create(original), at: right) == nil)
    fixture.switchApp("example.two")
    let id = try #require(drafts.stage(.create(original), at: right))
    #expect(drafts.confirm(id))
    #expect(try fixture.file.encoded() == before)
  }
}
