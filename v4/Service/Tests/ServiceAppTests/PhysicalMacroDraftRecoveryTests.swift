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
      perform: { _ in Issue.record("Replayed"); return true },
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
    reserveKeyboardSequence(fixture)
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
          .simulate(grant, wait: { _ in Issue.record("Advanced after release failure") }, perform: { edge in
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
          })
        #expect(!completed && failure != "throw")
      } catch Failure.release { #expect(failure == "throw") }
      #expect(edges == [.keyDown(request, stroke), .keyUp(request, stroke)])
    }
    try await task.value
    try await verifyReleaseRecovery(
      fixture: fixture,
      drafts: drafts,
      grant: grant,
      request: request,
      stroke: stroke,
    )
  }

  private func verifyReleaseRecovery(
    fixture: PhysicalMacroDraftTests.Fixture,
    drafts: PhysicalMacroDrafts,
    grant: PhysicalMacroDrafts.Authorization,
    request: Dictionary<PhysicalMacroDrafts.CommandRequest, UUID>.Keys.Element?,
    stroke: MacroSession.Stroke,
  ) async throws {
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
      perform: { _ in Issue.record("Resumed"); return true },
    )
    #expect(!resumed)
    #expect(drafts.planPlayback(at: right) != nil)
  }

  @Test(arguments: ["unknown", "pid", "launch", "generation", "wrongID", "stillRunning", "terminated", "reusedPID"])
  func `only confirmed original process exit retires a failed release without another edge`(
    _ change: String,
  ) async throws {
    let fixture = try Fixture()
    let (drafts, stroke) = try recorded(fixture)
    let grant = try authorized(drafts, fixture)
    let key = try await simulateFailedRelease(
      fixture: fixture,
      drafts: drafts,
      grant: grant,
      change: change,
    )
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
        perform: { _ in Issue.record("Replayed"); return true },
      )
      #expect(!replay)
      if change == "reusedPID" {
        #expect(drafts.planPlayback(at: right) == nil)
        #expect(drafts.stage(.replace([.tap(stroke)]), at: right) != nil)
      }
    }
  }

  private func simulateFailedRelease(
    fixture: PhysicalMacroDraftTests.Fixture,
    drafts: PhysicalMacroDrafts,
    grant: PhysicalMacroDrafts.Authorization,
    change: String,
  ) async throws -> PhysicalMacroDrafts.OutstandingKey {
    let origin = fixture.target
    let launch = fixture.launched
    let scope = fixture.scope
    let completed = try await drafts.simulate(grant, wait: { _ in Issue.record("Advanced") }, perform: { edge in
      if case .keyDown = edge { return true }
      fixture.focusAvailable = false
      fixture.termination = .init(scope: scope, pid: origin.pid, launchDate: launch)
      let held = try #require(drafts.outstandingKey)
      #expect(!drafts.retireTerminatedKey(held.id))
      return false
    })
    #expect(!completed)
    let key = try #require(drafts.outstandingKey)
    fixture.permissions.removeAll()
    if change == "unknown" { fixture.termination = nil }
    if change == "pid" { fixture.termination = .init(scope: scope, pid: origin.pid + 1, launchDate: launch) }
    if change == "launch" { fixture.termination = .init(
      scope: scope,
      pid: origin.pid,
      launchDate: launch.addingTimeInterval(1),
    ) }
    if change == "generation" {
      fixture.termination = .init(
        scope: .init(bundleID: scope.bundleID, generation: UUID()),
        pid: origin.pid,
        launchDate: launch,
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
    return key
  }

  @Test(arguments: ["window", "process", "generation", "focus", "missing", "wrongID"])
  func `release recovery never retargets an outstanding key`(_ change: String) async throws {
    let fixture = try Fixture()
    let (drafts, _) = try recorded(fixture)
    let grant = try authorized(drafts, fixture)
    let completed = try await drafts.simulate(grant, wait: { _ in }, perform: {
      if case .keyDown = $0 { return true }
      return false
    })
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

  private func reserveKeyboardSequence(_ fixture: Fixture) {
    fixture.reserve(#"{"key":"a"}"#)
    fixture.file.configurations[0].groups[0].workflows[0].commands = [
      .init(
        id: "keys",
        name: "",
        isEnabled: true,
        kind: "keyboardCommand",
        content: .keyboardSequence(.init(
          keys: [.init(keyCode: 123, modifiers: [.shift]), .init(keyCode: 124)],
          meta: .init(id: "keys"),
        )),
      ),
    ]
  }
}
