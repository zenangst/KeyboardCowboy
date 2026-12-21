@testable import Configuration
import CoreGraphics
import Foundation
import IOKit.hidsystem
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
extension PhysicalMacroDraftTests {
  @Test(arguments: ["serial", "concurrent"], ["serial", "concurrent"])
  func `macro references force serial timing without overriding nested calls`(
    _ parent: String,
    _ child: String,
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
    _ change: String,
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
          meta: .init(delay: 37, id: id),
        )),
      )
    }
    var row = fixture.file.configurations[0].groups[0].workflows[0]
    let mixed = mode == "mixed"
    row.execution = mixed ? "concurrent" : mode
    row.commands = [keys("first"), keys("off", enabled: false), mixed ? row.commands[0] : keys("second")]
    fixture.file.configurations[0].groups[0].workflows = [row]
    try await verifyMacroPlayback(fixture: fixture, mixed: mixed, change: change)
    #expect(fixture.file.configurations[0].groups[0].workflows[0].execution == row.execution)
  }

  private func verifyMacroPlayback(
    fixture: PhysicalMacroDraftTests.Fixture,
    mixed: Bool,
    change: String,
  ) async throws {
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
    _ change: String,
  ) async throws {
    let fixture = try keyboardMacroFixture()
    let drafts = fixture.makeDrafts()
    let save = try #require(drafts.stage(.create([.workflow("owner")]), at: right))
    try #require(drafts.confirm(save))
    let plan = try #require(drafts.planPlayback(at: right))
    let review = try #require(drafts.review(plan))
    let leaf = try #require(review.commands.first { $0.command.workflowID == "leaf" })
    let outputs = try keyboardOutputs(fixture: fixture)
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

  private func keyboardMacroFixture() throws -> PhysicalMacroDraftTests.Fixture {
    let fixture = try Fixture()
    fixture.reserve(#"{"key":"a"}"#)
    fixture.nest()
    fixture.file.configurations[0].groups[0].workflows[2].commands = [
      .init(id: "keys", name: "", isEnabled: true, kind: "keyboardCommand", content: .keyboardSequence(.init(
        layoutPlayback: .init(keys: [
          .init(label: "a", modifiers: [.command, .rightOption]),
          .init(label: "q", modifiers: [.rightCommand, .option]),
        ], iterations: 2),
        meta: .init(id: "keys"),
      ))),
    ]
    return fixture
  }

  private func keyboardOutputs(
    fixture: PhysicalMacroDraftTests.Fixture,
  ) throws -> [MacroSession.Stroke] {
    let flags: CGEventFlags = [.maskCommand, .maskAlternate, .maskNonCoalesced]
    let a = try MacroSession.Stroke(
      keyCode: UInt16(#require(fixture.layout.keyCode(for: "a"))),
      flags: flags.rawValue | UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERALTKEYMASK),
    )
    let q = try MacroSession.Stroke(
      keyCode: UInt16(#require(fixture.layout.keyCode(for: "q"))),
      flags: flags.rawValue | UInt64(NX_DEVICERCMDKEYMASK | NX_DEVICELALTKEYMASK),
    )
    return [a, q, a, q]
  }

  @Test(arguments: ["cancel", "revoke", "focus", "mode"], [12.5, 20, 30, 40])
  func `interruption during serial delays stops nested playback`(
    _ change: String,
    _ milliseconds: Double,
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
      },
    )
    #expect(!completed)
    #expect(effects == (when == "before" ? [] : [.keyDown(nil, stroke), .keyUp(nil, stroke)]))
    let replay = try await drafts.simulate(
      authorization,
      wait: { _ in },
      perform: { _ in Issue.record("Replayed"); return true },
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
        perform: { _ in Issue.record("Transferred authorization"); return true },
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
}
