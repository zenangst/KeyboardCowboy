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
      perform: { _ in Issue.record("Stale nested effect"); return true },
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
        modifiers: [.option],
      )
    }
    #expect(fixture.revision == 1)
    #expect(fixture.file.macroWorkflowFingerprint("owner", in: fixture.scope.bundleID) != nil)
    let played = try await drafts.simulate(
      plan,
      wait: { _ in Issue.record("Unexpected delay") },
      perform: { _ in Issue.record("Stale effect"); return true },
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
      count: repetitions,
    ).flatMap { $0 })
    #expect(waits == Array(repeating: .milliseconds(5), count: repetitions * 2))
    let reused = try await drafts.simulate(
      plan,
      wait: { _ in },
      perform: { _ in Issue.record("Reused plan"); return true },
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
      "undated",
    ],
    [false, true],
  )
  func `stale playback stops before the next effect`(_ reason: String, during: Bool) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let plan = try authorized(drafts, fixture, iterations: 2)
    let origin = fixture.scope
    let target = fixture.target
    func invalidate() {
      self.invalidate(reason, fixture: fixture, drafts: drafts, planID: plan.planID, target: target)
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

  private func invalidate(
    _ reason: String,
    fixture: Fixture,
    drafts: PhysicalMacroDrafts,
    planID: UUID,
    target: WindowFocusTarget,
  ) {
    switch reason {
    case "pid": fixture.target = .init(id: target.id, pid: target.pid + 1, launchDate: target.launchDate)
    case "relaunch": fixture.target = .init(
        id: target.id,
        pid: target.pid,
        launchDate: Date(timeIntervalSince1970: 1001),
      )
    case "window": fixture.target = target.replacingWindow(with: 43)
    case "undated": fixture.target = .init(id: target.id, pid: target.pid, launchDate: nil)
    case "revision": fixture.revision += 1
    case "app": fixture.scope = .init(bundleID: "example.two", generation: fixture.scope.generation)
    case "generation": fixture.scope = .init(bundleID: "example.one", generation: UUID())
    case "missing": fixture.available = false
    default: invalidateConfiguration(reason, fixture: fixture, drafts: drafts, planID: planID)
    }
  }

  private func invalidateConfiguration(_ reason: String, fixture: Fixture, drafts: PhysicalMacroDrafts, planID: UUID) {
    switch reason {
    case "reserved": fixture.reserve(#"{"key":"q","modifiers":["r@"]}"#)
    case "command": fixture.reserve(#"{"key":"a"}"#, action: .missionControl)
    case "trigger": fixture.reserve(#"{"key":"b"}"#)
    case "removed": fixture.file.configurations[0].groups = []
    case "scope": fixture.file.configurations[0].groups[0]
      .rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.two"]}"#)
    case "disabled": fixture.file.configurations[0].groups[0].workflows[0].isEnabled = false
    case "ambiguous": fixture.file.configurations[0].groups += fixture.file.configurations[0].groups
    default: drafts.cancel(planID)
    }
  }
}
