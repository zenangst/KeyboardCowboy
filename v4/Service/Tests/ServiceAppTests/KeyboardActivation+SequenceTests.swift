import CoreGraphics
import KeyboardTriggers
import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
@Test(arguments: [false, true])
func `cancelling a native prefix replays only an unshared tap and drains the pair`(shared: Bool) throws {
  let binding = KeyboardTriggers.Binding(shortcuts: [
    .init(key: "a", modifiers: [.rightCommand]), .init(key: "b"),
  ])
  let compiler = KeyboardTriggers.Compiler { key, _ in ["a": 0, "b": 11, "c": 8][key] }
  let keys = try #require(compiler.signatures(for: binding.savedShortcuts))
  let reserved = try #require(compiler.signature(for: .init(key: "c")))
  var rules = [KeyboardTriggers.Rule(workflowID: "available", signature: keys[0], continuation: [keys[1]])]
  if shared {
    rules.append(.init(workflowID: "reserved", signature: keys[0], continuation: [reserved], isAvailable: false))
  }
  var matcher = KeyboardActivation.MatchingSession(rules: rules)
  var leader = KeyboardActivation.LeaderInput()
  let prefix = matcher.decide(keys[0], at: .zero, pid: 1, bundleID: nil)
  #expect(prefix.match == .partial && prefix.consumesPrefix == shared)
  #expect(leader.receive(keys[0], decision: prefix).isEmpty)
  matcher.reset()
  #expect(leader.takePrefix() == (shared ? [] : [keys[0]]))
  #expect(leader.takePrefix().isEmpty)
  #expect(leader.suppressPairEvent(.keyDown, keyCode: 0, isRepeat: true) == true)
  #expect(leader.suppressPairEvent(.keyUp, keyCode: 0, isRepeat: false) == true)
  #expect(!leader.isDraining)
  for leaf in [keys[1], reserved] {
    let decision = matcher.decide(leaf, at: .milliseconds(10), pid: 1, bundleID: nil)
    #expect(decision.match == .noMatch && decision.disposition == .passThrough)
    #expect(leader.receive(leaf, decision: decision).isEmpty)
  }
}

@MainActor
@Test func `a shared consuming prefix never replays on a blocked leaf or a genuine root retry`() {
  let root = KeyboardTriggers.Signature(keyCode: 1, flags: 0)
  let available = KeyboardTriggers.Signature(keyCode: 2, flags: 0)
  let blocked = KeyboardTriggers.Signature(keyCode: 3, flags: 0)
  let other = KeyboardTriggers.Signature(keyCode: 4, flags: 0)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "available", signature: root, continuation: [available]),
    .init(workflowID: "unapproved", signature: root, continuation: [blocked], isAvailable: false),
    .init(workflowID: "standalone", signature: other),
  ])
  var leader = KeyboardActivation.LeaderInput()
  for leaf in [blocked, other] {
    let prefix = matcher.decide(root, at: .zero, pid: 1, bundleID: nil)
    #expect(leader.receive(root, decision: prefix).isEmpty)
    #expect(leader.suppressPairEvent(.keyUp, keyCode: root.keyCode, isRepeat: false) == true)
    let decision = matcher.decide(leaf, at: .zero, pid: 1, bundleID: nil)
    #expect(decision.match == (leaf == blocked ? .unavailable : .exact("standalone")))
    #expect(leader.receive(leaf, decision: decision).isEmpty)
    #expect(leader.suppressPairEvent(.keyDown, keyCode: leaf.keyCode, isRepeat: true) == true)
    #expect(leader.suppressPairEvent(.keyUp, keyCode: leaf.keyCode, isRepeat: false) == true)
    #expect(!leader.isDraining)
  }
}

@MainActor
@Test func `keyboard sequence routes without suppressing and ignores repeats and service events`() throws {
  let fn = CGEventFlags.maskSecondaryFn
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: fn.rawValue)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: fn.rawValue)
  var session = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "sequence", signature: first, continuation: [second], passthrough: true, allowRepeat: false),
  ])
  let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
  var matches: [String] = []
  func key(
    _ signature: KeyboardTriggers.Signature,
    at time: Int,
    repeat isRepeat: Bool = false,
    synthetic: Bool = false,
  ) throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
    event.flags = .init(rawValue: signature.flags)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    if synthetic { event.setIntegerValueField(.eventSourceUserData, value: KeyboardActivation.syntheticSignature) }
    let forwarded = router.route(event, type: .keyDown) { event in
      KeyboardActivation.route(event, remap: { _ in true }, match: { raw in
        guard let chord = KeyboardActivation.signature(for: raw),
              let match = session.receive(chord, at: .milliseconds(time), pid: 42, bundleID: "com.example.fixture")
        else { return }

        matches.append(match)
      }) ? .passThrough : .suppress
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
@Test func `keyboard sequence invalidates on mismatch app change or reload`() {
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
@Test func `matched leader consumes both physical key pairs and does not replay`() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  let prefix = matcher.decide(first, at: .zero, pid: 1, bundleID: "com.example.fixture")
  #expect(prefix.match == .partial)
  #expect(prefix.disposition == .suppress)
  #expect(leader.receive(first, decision: prefix).isEmpty)
  let repeatSuppressed = leader.suppressPairEvent(.keyDown, keyCode: first.keyCode, isRepeat: true)
  let prefixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(repeatSuppressed)
  #expect(prefixReleaseSuppressed)

  let match = matcher.decide(second, at: .milliseconds(100), pid: 1, bundleID: "com.example.fixture")
  #expect(match.match == .exact("leader"))
  #expect(match.disposition == .suppress)
  #expect(leader.receive(second, decision: match, completesLeader: matcher.completesLeader(match)).isEmpty)
  #expect(leader.takePrefix().isEmpty)
  let suffixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: second.keyCode, isRepeat: false)
  #expect(suffixReleaseSuppressed)
  #expect(!leader.isDraining)
}

@MainActor
@Test func `a consuming single chord does not discard an unmatched leader`() {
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
  #expect(leader.receive(single, decision: match, completesLeader: matcher.completesLeader(match)) == [first])
  let release = leader.suppressPairEvent(.keyUp, keyCode: single.keyCode, isRepeat: false)
  #expect(release)
}

@MainActor
@Test func `leader mismatch or expiry returns A prefix once and drains unreleased keys`() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  let wrong = KeyboardTriggers.Signature(keyCode: 7, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  func press(_ key: KeyboardTriggers.Signature, at time: Duration) -> [KeyboardTriggers.Signature] {
    leader.receive(key, decision: matcher.decide(key, at: time, pid: 1, bundleID: "com.example.fixture"))
  }

  #expect(press(first, at: .zero).isEmpty)
  #expect(press(wrong, at: .milliseconds(100)) == [first])
  #expect(leader.takePrefix().isEmpty)
  let wrongReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: wrong.keyCode, isRepeat: false)
  let mismatchedPrefixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(!wrongReleaseSuppressed)
  #expect(mismatchedPrefixReleaseSuppressed)
  #expect(press(first, at: .milliseconds(200)).isEmpty)
  #expect(press(second, at: .milliseconds(950)) == [first])
  #expect(leader.takePrefix().isEmpty)
  let expiredPrefixReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(expiredPrefixReleaseSuppressed)
}

@MainActor
@Test func `clearing pending leader does not forward its physical release after reload`() {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "leader", signature: first, continuation: [second], allowRepeat: false),
  ])
  var leader = KeyboardActivation.LeaderInput()
  _ = leader.receive(first, decision: matcher.decide(first, at: .zero, pid: 1, bundleID: "com.example.fixture"))
  #expect(leader.takePrefix() == [first])
  matcher.reset()
  #expect(leader.takePrefix().isEmpty)
  #expect(matcher.decide(second, at: .milliseconds(50), pid: 1, bundleID: "com.example.fixture").match == .noMatch)
  #expect(leader.isDraining)
  let firstReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  let secondReleaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(firstReleaseSuppressed)
  #expect(!secondReleaseSuppressed)
  #expect(!leader.isDraining)
}

@Test(arguments: [true, false])
@MainActor
func `three chord sequence does not run until it completes`(suppresses: Bool) {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  let third = KeyboardTriggers.Signature(keyCode: 2, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "chain", signature: first, continuation: [second, third], passthrough: !suppresses),
  ])
  var leader = KeyboardActivation.LeaderInput()
  let expectedDisposition: KeyboardTriggers.Decision.Disposition = suppresses ? .suppress : .passThrough
  for (index, key) in [first, second, third].enumerated() {
    let decision = matcher.decide(key, at: .milliseconds(index * 500), pid: 1, bundleID: "com.example.fixture")
    #expect(decision.match == (index == 2 ? .exact("chain") : .partial))
    #expect(decision.disposition == expectedDisposition)
    let replay = leader.receive(
      key, decision: decision, extendsPrefix: matcher.pendingChordCount > 1,
      completesLeader: matcher.completesLeader(decision),
    )
    #expect(replay.isEmpty)
    let releaseSuppressed = leader.suppressPairEvent(.keyUp, keyCode: key.keyCode, isRepeat: false)
    #expect(releaseSuppressed == suppresses)
  }
  #expect(leader.takePrefix().isEmpty)
}

@Test(arguments: ["mismatch", "restart", "timeout", "reload"])
@MainActor
func `interrupted leader chain replays all buffered chords in order`(interruption: String) {
  let first = KeyboardTriggers.Signature(keyCode: 12, flags: 1)
  let second = KeyboardTriggers.Signature(keyCode: 1, flags: 1)
  let third = KeyboardTriggers.Signature(keyCode: 2, flags: 1)
  let wrong = KeyboardTriggers.Signature(keyCode: 13, flags: 1)
  var matcher = KeyboardActivation.MatchingSession(rules: [
    .init(workflowID: "chain", signature: first, continuation: [second, third]),
  ])
  var leader = KeyboardActivation.LeaderInput()
  func press(_ key: KeyboardTriggers.Signature, at time: Duration) -> [KeyboardTriggers.Signature] {
    let decision = matcher.decide(key, at: time, pid: 1, bundleID: "com.example.fixture")
    return leader.receive(
      key, decision: decision, extendsPrefix: matcher.pendingChordCount > 1,
      completesLeader: matcher.completesLeader(decision),
    )
  }
  #expect(press(first, at: .zero).isEmpty)
  let firstRelease = leader.suppressPairEvent(.keyUp, keyCode: first.keyCode, isRepeat: false)
  #expect(firstRelease)
  #expect(press(second, at: .milliseconds(100)).isEmpty)
  #expect(leader.prefix == [first, second])
  switch interruption {
  case "restart":
    #expect(press(first, at: .milliseconds(200)) == [first, second])
    #expect(leader.takePrefix() == [first])
  case "timeout":
    #expect(press(third, at: .milliseconds(850)) == [first, second])
  case "reload":
    matcher.reset()
    #expect(leader.takePrefix() == [first, second])
  default:
    #expect(press(wrong, at: .milliseconds(200)) == [first, second])
  }
  #expect(leader.takePrefix().isEmpty)
  let secondRelease = leader.suppressPairEvent(.keyUp, keyCode: second.keyCode, isRepeat: false)
  #expect(secondRelease)
}
