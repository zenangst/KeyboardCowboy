import CoreGraphics
import KeyboardTriggers
import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
@Test func keyboardSequenceRoutesWithoutSuppressingAndIgnoresRepeatsAndServiceEvents() throws {
  let fn = CGEventFlags.maskSecondaryFn
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: fn.rawValue)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: fn.rawValue)
  var session = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "sequence", signature: first, continuation: [second], passthrough: true, allowRepeat: false),
  ])
  let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
  var matches: [String] = []
  func key(_ signature: KeyboardTriggers.Signature, at time: Int, repeat isRepeat: Bool = false, synthetic: Bool = false) throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
    event.flags = .init(rawValue: signature.flags)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    if synthetic { event.setIntegerValueField(.eventSourceUserData, value: KeyboardActivation.syntheticSignature) }
    let forwarded = router.route(event, type: .keyDown) { event in
      KeyboardActivation.route(event, remap: { _ in true }) { raw in
        if let chord = KeyboardActivation.signature(for: raw),
           let match = session.receive(chord, at: .milliseconds(time), pid: 42, bundleID: "com.example.fixture") {
          matches.append(match)
        }
      } ? .passThrough : .suppress
    }
    #expect(forwarded === event)
  }

  try key(first, at: 0)
  try key(second, at: 100, repeat: true)
  try key(second, at: 150, synthetic: true)
  #expect(matches.isEmpty)
  try key(second, at: 200)
  try key(second, at: 300, repeat: true)
  try key(first, at: 400)
  try key(first, at: 900, repeat: true)
  try key(second, at: 1150)
  #expect(matches == ["sequence"])
}

@MainActor
@Test func keyboardSequenceInvalidatesOnMismatchAppChangeOrReload() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  let single = KeyboardTriggers.Signature(keyCode: 7, flags: 1)
  var session = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "sequence", signature: first, continuation: [second], passthrough: true, allowRepeat: false),
    .init(workflowID: "single", signature: single, passthrough: true, allowRepeat: false),
  ])
  func receive(_ chord: KeyboardTriggers.Signature, _ ms: Int, pid: pid_t = 42) -> String? {
    session.receive(chord, at: .milliseconds(ms), pid: pid, bundleID: "com.example.fixture")
  }

  #expect(receive(first, 0) == nil)
  #expect(receive(single, 50) == "single")
  #expect(receive(second, 100) == nil)
  #expect(receive(first, 200) == nil)
  #expect(receive(second, 250, pid: 43) == nil)
  #expect(receive(first, 300) == nil)
  session.reset() // App switched away and back, or the activation was reloaded.
  #expect(receive(second, 350) == nil)
  #expect(receive(first, 400) == nil)
  #expect(receive(second, 450) == "sequence")
}

@MainActor
@Test func matchedLeaderConsumesBothPhysicalKeyPairsAndDoesNotReplay() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  let prefix = matcher.decide(first, at: .zero, pid: 1, bundleID: "com.example.fixture")
  #expect(prefix.match == .partial)
  #expect(prefix.disposition == .suppress)
  #expect(leader.receive(first, decision: prefix) == nil)
  let repeatSuppressed = leader.suppressPairEvent(.keyDown, keyCode: first.keyCode, isRepeat: true)
  let prefixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(repeatSuppressed)
  #expect(prefixReleaseSuppressed)

  let match = matcher.decide(second, at: .milliseconds(100), pid: 1, bundleID: "com.example.fixture")
  #expect(match.match == .exact("leader"))
  #expect(match.disposition == .suppress)
  #expect(leader.receive(second, decision: match, completesLeader: matcher.completesLeader(match)) == nil)
  #expect(leader.takePrefix() == nil)
  let suffixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: second.keyCode, isRepeat: false)
  #expect(suffixReleaseSuppressed)
  #expect(!leader.isDraining)
}

@MainActor
@Test func aConsumingSingleChordDoesNotDiscardAnUnmatchedLeader() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  let single = KeyboardTriggers.Signature(keyCode: 7, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
    .init(workflowID: "single", signature: single, allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  _ = leader.receive(first, decision: matcher.decide(first, at: .zero, pid: 1, bundleID: nil))
  let match = matcher.decide(single, at: .milliseconds(50), pid: 1, bundleID: nil)
  #expect(match.match == .exact("single"))
  #expect(match.disposition == .suppress)
  #expect(!matcher.completesLeader(match))
  #expect(leader.receive(single, decision: match, completesLeader: matcher.completesLeader(match)) == first)
  let release = leader.suppressPairEvent(.keyUp, keyCode: single.keyCode, isRepeat: false)
  #expect(release)
}

@MainActor
@Test func leaderMismatchOrExpiryReturnsAPrefixOnceAndDrainsUnreleasedKeys() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  let wrong = KeyboardTriggers.Signature(keyCode: 7, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  func press(_ key: KeyboardTriggers.Signature, at time: Duration) -> KeyboardTriggers.Signature? {
    leader.receive(key, decision: matcher.decide(key, at: time, pid: 1, bundleID: "com.example.fixture"))
  }

  #expect(press(first, at: .zero) == nil)
  #expect(press(wrong, at: .milliseconds(100)) == first)
  #expect(leader.takePrefix() == nil)
  let wrongReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: wrong.keyCode, isRepeat: false)
  let mismatchedPrefixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(!wrongReleaseSuppressed)
  #expect(mismatchedPrefixReleaseSuppressed)
  #expect(press(first, at: .milliseconds(200)) == nil)
  #expect(press(second, at: .milliseconds(950)) == first)
  #expect(leader.takePrefix() == nil)
  let expiredPrefixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(expiredPrefixReleaseSuppressed)
}

@MainActor
@Test func clearingPendingLeaderDoesNotForwardItsPhysicalReleaseAfterReload() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  _ = leader.receive(first, decision: matcher.decide(first, at: .zero, pid: 1, bundleID: "com.example.fixture"))
  #expect(leader.takePrefix() == first)
  matcher.reset()
  #expect(leader.takePrefix() == nil)
  #expect(matcher.decide(second, at: .milliseconds(50), pid: 1, bundleID: "com.example.fixture").match == .noMatch)
  #expect(leader.isDraining)
  let firstReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  let secondReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(firstReleaseSuppressed)
  #expect(!secondReleaseSuppressed)
  #expect(!leader.isDraining)
}
