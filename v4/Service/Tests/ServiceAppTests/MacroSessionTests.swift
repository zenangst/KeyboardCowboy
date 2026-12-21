import Carbon
import Foundation
import KeyboardTriggers
@testable import ServiceApp
import Testing

@MainActor
struct MacroSessionTests {
  private let key = MacroSession.Stroke(keyCode: 1, flags: 2)
  private let other = MacroSession.Stroke(keyCode: 1, flags: 4)
  private let app = MacroSession.Scope(bundleID: "example.a", generation: UUID())

  @Test func `navigation controls only save explicit physical arrows`() async throws {
    let controls = NavigationMacros()
    controls.open(bundleID: "a", remove: false)
    let left = UInt16(kVK_LeftArrow)
    controls.receive(code: left, flags: [], sourcePID: 0, repeated: false)
    controls.begin()
    for code in [kVK_ANSI_A, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab] {
      controls.receive(code: UInt16(code), flags: [], sourcePID: 0, repeated: false)
    }
    controls.receive(code: left, flags: .maskCommand, sourcePID: 0, repeated: false)
    controls.receive(code: left, flags: [], sourcePID: 42, repeated: false)
    controls.receive(code: left, flags: [], sourcePID: 0, repeated: true)
    #expect(controls.steps.isEmpty && !controls.confirm())
    controls.receive(code: left, flags: [.maskShift, .maskNumericPad], sourcePID: 0, repeated: false)
    #expect(controls.confirm())
    let original = [MacroSession.Stroke(keyCode: left, flags: CGEventFlags.maskShift.rawValue)]
    controls.select(2)
    #expect(controls.steps.isEmpty)
    controls.select(1)
    controls.begin()
    for _ in 0 ..< 33 { controls.receive(code: left, flags: [], sourcePID: 0, repeated: false) }
    #expect(controls.steps.count == 32)
    controls.close()
    controls.open(bundleID: "b", remove: true)
    #expect(controls.steps.isEmpty)
    for confirm in [false, true] {
      controls.open(bundleID: "a", remove: true)
      #expect(controls.steps == original)
      controls.begin()
      let played = try await controls.play(
        authorized: { true },
        focused: { true },
        tap: { _ in Issue.record("Delete played input") },
      )
      #expect(!played)
      if confirm { #expect(controls.confirm()) }
      controls.close()
    }
    controls.open(bundleID: "a", remove: false)
    #expect(controls.steps.isEmpty)
  }

  @Test func `deleting a navigation slot preserves every other app and slot`() {
    let controls = NavigationMacros()
    for app in ["example.a", "example.b"] {
      controls.open(bundleID: app, remove: false)
      for slot in 1 ... 9 {
        controls.select(slot)
        controls.begin()
        for _ in 0 ..< slot {
          controls.receive(
            code: UInt16(kVK_LeftArrow),
            flags: app == "example.a" ? [] : .maskShift,
            sourcePID: 0,
            repeated: false,
          )
        }
        #expect(controls.confirm())
      }
    }
    controls.open(bundleID: "example.a", remove: true)
    controls.select(5)
    controls.begin()
    #expect(controls.confirm())
    for app in ["example.a", "example.b"] {
      controls.open(bundleID: app, remove: false)
      for slot in 1 ... 9 {
        controls.select(slot)
        let count = app == "example.a" && slot == 5 ? 0 : slot
        let stroke = MacroSession.Stroke(
          keyCode: UInt16(kVK_LeftArrow),
          flags: app == "example.a" ? 0 : CGEventFlags.maskShift.rawValue,
        )
        #expect(controls.steps == Array(repeating: stroke, count: count))
      }
    }
  }

  @Test(arguments: ["allowed", "denied", "revoked", "lost", "closed", "second"])
  func `navigation playback rechecks every tap`(_ scenario: String) async throws {
    let controls = NavigationMacros()
    controls.open(bundleID: "a", remove: false)
    controls.begin()
    for code in [kVK_UpArrow, kVK_DownArrow] {
      controls.receive(code: UInt16(code), flags: [], sourcePID: 0, repeated: false)
    }
    #expect(controls.confirm())
    var allowed = scenario != "denied"
    var output: [UInt16] = []
    let result = try await controls.play(authorized: { allowed }, focused: {
      if scenario == "revoked" { allowed = false }
      if scenario == "closed" { controls.close() }
      return scenario != "lost" && (scenario != "second" || output.isEmpty)
    }, tap: { output.append($0.keyCode) })
    #expect(result == (scenario == "allowed"))
    let expected = scenario == "allowed" ? [kVK_UpArrow, kVK_DownArrow] : scenario == "second" ? [kVK_UpArrow] : []
    #expect(output.map(Int.init) == expected)
  }

  private func record(_ session: MacroSession, _ steps: [MacroSession.Step]) throws {
    let id = try #require(session.begin(.record))
    #expect(session.choose(key, for: id))
    for step in steps { #expect(session.append(step, to: id)) }
    #expect(session.confirm(key, for: id))
  }

  private func replay(_ session: MacroSession) async throws -> [MacroSession.Step] {
    var output: [MacroSession.Step] = []
    let played = try await session.play(key, wait: { _ in }, perform: { output.append($0); return true })
    #expect(played == !output.isEmpty)
    return output
  }

  @Test(arguments: ["cancel", "focus", "return", "permission", "empty", "wrong", "replace"])
  func `staged overwrite`(_ scenario: String) async throws {
    var focus: MacroSession.Scope? = app
    let session = MacroSession { focus }
    try record(session, [.workflow("original")])
    let id = try #require(session.begin(.record))
    #expect(session.choose(key, for: id))
    #expect(!session.append(.tap(key), to: id))
    if scenario != "empty" { #expect(session.append(.tap(other), to: id)) }
    switch scenario {
    case "cancel": session.cancel()
    case "focus": focus = .init(bundleID: "example.b", generation: UUID())
    case "return": focus = .init(bundleID: app.bundleID, generation: UUID())
    case "permission": focus = nil
    default: break
    }
    #expect(session.confirm(scenario == "wrong" ? other : key, for: id) == (scenario == "replace"))
    focus = .init(bundleID: app.bundleID, generation: UUID())
    let output = try await replay(session)
    #expect(output == (scenario == "replace" ? [.tap(other)] : [.workflow("original")]))
  }

  @Test(arguments: ["cancel", "wrong", "focus", "miss", "confirm"])
  func `deletion needs same app and explicit confirmation`(_ scenario: String) async throws {
    var focus = app
    let session = MacroSession { focus }
    try record(session, [.workflow("a")])
    focus = .init(bundleID: "example.b", generation: UUID())
    #expect(try await replay(session).isEmpty)
    try record(session, [.workflow("b")])
    let id = try #require(session.begin(.remove))
    #expect(session.choose(scenario == "miss" ? other : key, for: id) == (scenario != "miss"))
    if scenario == "cancel" { session.cancel() }
    if scenario == "focus" { focus = app }
    #expect(session.confirm(scenario == "wrong" ? other : key, for: id) == (scenario == "confirm"))
    focus = .init(bundleID: "example.b", generation: UUID())
    let output = try await replay(session)
    #expect(output == (scenario == "confirm" ? [] : [.workflow("b")]))
    focus = app
    #expect(try await replay(session) == [.workflow("a")])
  }

  @Test(arguments: [0, 2, 11])
  func `playback uses injected effects in order`(_ count: Int) async throws {
    let session = MacroSession { app }
    let steps: [MacroSession.Step] = [
      .tap(.init(keyCode: UInt16(kVK_Escape), flags: 0)),
      .workflow("fixture"),
      .tap(other),
    ]
    try record(session, steps)
    var output: [MacroSession.Step] = []
    var delays: [Duration] = []
    let played = try await session.play(key, iterations: count, wait: { delays.append($0) }, perform: {
      output.append($0)
      return true
    })
    let repeats = count == 0 ? 1 : count == 11 ? 10 : 2
    #expect(played && output == Array(repeating: steps, count: repeats).flatMap { $0 })
    let cadence: [Duration] = [.milliseconds(25), .milliseconds(5), .milliseconds(5), .milliseconds(5)]
    #expect(delays == Array(repeating: cadence, count: repeats).flatMap { $0 })
  }

  @Test func `stale confirmation cannot delete or cancel A newer draft`() async throws {
    var focus = app
    let session = MacroSession { focus }
    try record(session, [.workflow("original")])
    let old = try #require(session.begin(.remove))
    #expect(session.choose(key, for: old))
    focus = .init(bundleID: app.bundleID, generation: UUID())
    let current = try #require(session.begin(.record))
    #expect(session.choose(key, for: current))
    #expect(!session.confirm(key, for: old))
    #expect(session.append(.tap(other), to: current))
    session.cancel()
    #expect(try await replay(session) == [.workflow("original")])
  }

  @Test(arguments: [kVK_Escape, kVK_Return])
  func `cancel during special key delay`(_ code: Int) async throws {
    let session = MacroSession { app }
    try record(session, [.tap(.init(keyCode: UInt16(code), flags: 0))])
    let played = try await session.play(key, wait: { duration in
      #expect(duration == .milliseconds(25))
      session.cancel()
    }, perform: { _ in
      Issue.record("Cancelled step reached playback")
      return true
    })
    #expect(!played)
  }

  @Test(arguments: ["focus", "reentrant", "failed", "throw"])
  func `interrupted playback never falls through`(_ scenario: String) async throws {
    var focus = app
    let session = MacroSession { focus }
    try record(session, [.tap(other), .workflow("later")])
    var attempts = 0
    var next: UUID?
    do {
      let played = try await session.play(key, wait: { _ in
        if scenario == "focus" { focus = .init(bundleID: "example.b", generation: UUID()) }
        if scenario == "reentrant" {
          session.cancel()
          next = session.begin(.remove)
        }
      }, perform: { _ in
        attempts += 1
        if scenario == "throw" { throw CancellationError() }
        return scenario != "failed"
      })
      #expect(!played && scenario != "throw")
    } catch is CancellationError { #expect(scenario == "throw") }
    #expect(attempts == 1)
    if scenario == "reentrant" {
      let id = try #require(next)
      #expect(session.choose(key, for: id))
      session.cancel()
    }
    focus = app
    #expect(try await replay(session) == [.tap(other), .workflow("later")])
  }
}
