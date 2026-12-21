import AppKit
import Commands
import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
private func peekEvent(
  _ type: CGEventType, code: UInt16 = 12, at milliseconds: UInt64,
  sourcePID: Int64 = 0, keyboardType: Int64 = 40, repeats: Bool = false, synthetic: Bool = false,
  _ handle: (MachPortSystem.InterceptedEvent) -> Void,
) throws {
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
  event.type = type
  event.timestamp = milliseconds * 1_000_000
  event.setIntegerValueField(.eventSourceUnixProcessID, value: sourcePID)
  event.setIntegerValueField(.keyboardEventKeyboardType, value: keyboardType)
  event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
  if synthetic { event.setIntegerValueField(.eventSourceUserData, value: KeyboardActivation.syntheticSignature) }
  let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
  _ = router.route(event, type: type) { event in
    handle(event)
    return .passThrough
  }
}

@MainActor
private func makePeek(
  press: @escaping KeyboardActivation.Peek.Press,
) throws -> KeyboardActivation.Peek {
  var peek: KeyboardActivation.Peek?
  try peekEvent(.keyDown, at: 10) { event in
    guard let key = KeyboardActivation.PeekKey(event) else { return }

    let command = Command.Application(action: .peek, application: .init(
      bundleIdentifier: "com.example.peek", bundleName: "Peek", path: "/Applications/Peek.app",
    ))
    peek = .init(key: key, at: event.event.timestamp, command: command, source: .current, perform: press)
  }
  return try #require(peek)
}

@Test(arguments: [9, 509, 510, 511])
@MainActor
func `peek release uses the original event time and waits for successful press`(releaseTime: UInt64) async throws {
  var effects: [String] = []
  let peek = try makePeek { _, source in
    effects.append("press")
    return .init(target: source, previous: nil)
  }
  let release: KeyboardActivation.Peek.Release = { _, _ in effects.append("release") }

  try peekEvent(.keyUp, at: releaseTime, synthetic: true) { _ in Issue.record("Synthetic key-up reached Peek") }
  try peekEvent(.keyUp, code: 13, at: releaseTime) { #expect(peek.receive($0, release: release) == .unrelated) }
  try peekEvent(.keyUp, at: releaseTime, sourcePID: 99) { #expect(peek.receive($0, release: release) == .unrelated) }
  try peekEvent(.keyUp, at: releaseTime, keyboardType: 41) { #expect(peek.receive($0, release: release) == .unrelated) }
  try peekEvent(.keyDown, at: releaseTime, repeats: true) { #expect(peek.receive($0, release: release) == .suppress) }
  try peekEvent(.keyUp, at: releaseTime) { #expect(peek.receive($0, release: release) == .released) }
  try peekEvent(.keyUp, at: releaseTime + 100) { #expect(peek.receive($0, release: release) == .unrelated) }
  #expect(effects.isEmpty)
  await peek.finish()
  #expect(effects == (releaseTime == 511 ? ["press", "release"] : ["press"]))
}

@Test(arguments: ["hold", "tap", "lost", "mismatch", "cancel"])
@MainActor func `last application return requires the original process pair`(scenario: String) async throws {
  let source = NSRunningApplication.current
  let target = try injectedKeyboardTarget()
  var calls: [String] = []
  var pending: KeyboardActivation.Peek?
  try peekEvent(.keyDown, at: 10) { event in
    guard let key = KeyboardActivation.PeekKey(event) else { return }

    pending = .init(key: key, at: event.event.timestamp, source: source, workflowID: "last") { id, from, expected in
      #expect(id == "last")
      if let expected {
        #expect(from == target && expected == source)
        calls.append("return")
        return nil
      }
      #expect(from == source)
      calls.append("press")
      return .init(target: scenario == "mismatch" ? source : target, previous: source)
    }
  }
  let peek = try #require(pending)
  let deadline = ContinuousClock.now + .seconds(1)
  while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
  peek.applicationActivated(target)
  if scenario == "lost" { peek.applicationActivated(nil) }
  if scenario == "cancel" { peek.cancel() }
  try peekEvent(.keyUp, at: scenario == "tap" ? 510 : 511) { #expect(peek.receive($0, release: nil) == .released) }
  await peek.finish()
  #expect(calls == (scenario == "hold" ? ["press", "return"] : ["press"]))
}

@Test(arguments: ["pressFailure", "reload", "ambiguousDown", "unknownFocus"])
@MainActor
func `peek drains the owned key up without acting after failure or cancellation`(interruption: String) async throws {
  let peek = try makePeek { _, source in
    interruption == "pressFailure" ? nil : .init(target: source, previous: nil)
  }
  let release: KeyboardActivation.Peek.Release = { _, _ in Issue.record("Cancelled Peek performed release") }
  if interruption == "reload" { peek.cancel() }
  if interruption == "unknownFocus" { peek.applicationActivated(nil) }
  if interruption == "ambiguousDown" {
    try peekEvent(.keyDown, at: 50) { #expect(peek.receive($0, release: release) == .suppress) }
  }
  try peekEvent(.keyUp, at: 700) { #expect(peek.receive($0, release: release) == .released) }
  await peek.finish()
}
