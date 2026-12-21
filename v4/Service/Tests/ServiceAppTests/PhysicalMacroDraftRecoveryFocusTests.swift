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
  @Test(arguments: ["missing", "bundle", "pid", "launch", "system", "window", "owner", "generation"], [false, true])
  func `independent focus disagreement blocks playback despite unchanged context`(
    _ reason: String,
    during: Bool,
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
      .init(id: origin.id, pid: origin.pid, launchDate: nil),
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
      flags: flags.rawValue | UInt64(NX_DEVICERCMDKEYMASK | NX_DEVICELALTKEYMASK),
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
    "removed",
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
    invalidateRecording(reason, fixture: fixture, drafts: drafts, id: id)
    #expect(drafts.inject(.workflow(reason == "unknown" ? "missing" : "owner"), into: id) == .rejected)
    #expect(!drafts.confirm(id))
    fixture.scope = scope
    fixture.available = true
    fixture.reserve(#"{"key":"a"}"#)
    #expect(drafts.steps(for: r) == original)
    #expect(drafts.stage(.record(.replace), at: right) != nil)
  }

  private func invalidateRecording(_ reason: String, fixture: Fixture, drafts: PhysicalMacroDrafts, id: UUID) {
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
      changeReservation(reason, fixture: fixture)
    default: break
    }
  }

  private func changeReservation(_ reason: String, fixture: Fixture) {
    if reason == "reserved" { fixture.reserve(#"{"key":"q","modifiers":["r@"]}"#) } else { fixture.revision += 1 }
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
    #"{"key":"unresolved fixture"}"#,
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
