import KeyboardTriggers
import Testing

private typealias Triggers = KeyboardTriggers
private let leader = Triggers.Signature(keyCode: 0, flags: 0)
private let b = Triggers.Signature(keyCode: 1, flags: 0)
private let c = Triggers.Signature(keyCode: 2, flags: 0)

@Test func `owned incoming continuation cannot start scoped window shortcut`() {
  let app = "org.example.Editor"
  let k = Triggers.Signature(keyCode: 3, flags: 0)
  let session = Triggers.SequenceSession(matcher: .init(rules: [
    .init(workflowID: "available-sibling", signature: leader, allowedBundleIdentifiers: [app], continuation: [k]),
    .init(
      workflowID: "unavailable-incoming",
      signature: leader,
      allowedBundleIdentifiers: [app],
      continuation: [b, c],
      isAvailable: false,
    ),
    .init(workflowID: "open-and-tile", signature: c, allowedBundleIdentifiers: [app], continuation: [k]),
  ]), timeout: .seconds(1))

  var incoming = session
  #expect(incoming.receive(leader, at: .zero, frontmostBundleIdentifier: app) == .partial)
  #expect(incoming.receive(b, at: .milliseconds(20), frontmostBundleIdentifier: app) == .partial)
  let blocked = incoming.receiveDecision(c, at: .milliseconds(40), frontmostBundleIdentifier: app)
  #expect(blocked.match == .unavailable && blocked.disposition == .suppress)
  #expect(incoming.receive(k, at: .milliseconds(60), frontmostBundleIdentifier: app) == .noMatch)

  var standalone = session
  #expect(standalone.receive(c, at: .zero, frontmostBundleIdentifier: "org.example.Other") == .noMatch)
  #expect(standalone.receive(c, at: .milliseconds(20), frontmostBundleIdentifier: app) == .partial)
  #expect(standalone.receive(k, at: .milliseconds(40), frontmostBundleIdentifier: app) == .exact("open-and-tile"))
}

@Test func `leader prefix survives later partial in the same scope`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "leader", signature: leader, continuation: [b], leaderKey: true),
    .init(workflowID: "ordinary", signature: leader, continuation: [c], passthrough: true),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  let prefix = session.receiveDecision(leader, at: .zero, frontmostBundleIdentifier: nil)
  #expect(prefix.match == .partial)
  #expect(prefix.disposition == .suppress)
  #expect(session.receive(c, at: .milliseconds(10), frontmostBundleIdentifier: nil) == .exact("ordinary"))
  #expect(session.receive(b, at: .milliseconds(20), frontmostBundleIdentifier: nil) == .exact("leader"))
}

@Test func `available leaf does not replace the saved leader prefix`() {
  let matcher = Triggers.Matcher(rules: [
    .init(
      workflowID: "saved-leader",
      signature: leader,
      allowedBundleIdentifiers: ["app"],
      continuation: [b],
      leaderKey: true,
      isAvailable: false,
    ),
    .init(
      workflowID: "later-leaf",
      signature: leader,
      allowedBundleIdentifiers: ["app"],
      continuation: [b],
      holdDuration: .milliseconds(92),
    ),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(leader, at: .zero, frontmostBundleIdentifier: "app") == .partial)
  #expect(session.pressedLeader == leader)
  #expect(session.receive(b, at: .milliseconds(10), frontmostBundleIdentifier: "app") == .exact("later-leaf"))
  #expect(session.pressedLeader == leader)
}

@Test func `later exact or higher scope can replace the leader prefix`() {
  let leaderRule = Triggers.Rule(workflowID: "leader", signature: leader, continuation: [b], leaderKey: true)
  let exact = Triggers.Rule(workflowID: "exact", signature: leader)
  let appRule = Triggers.Rule(
    workflowID: "scoped",
    signature: leader,
    allowedBundleIdentifiers: ["app"],
    continuation: [c],
    passthrough: true,
  )
  let ordinary = Triggers.Rule(workflowID: "ordinary", signature: leader, continuation: [c], passthrough: true)
  var session = Triggers.SequenceSession(matcher: .init(rules: [leaderRule, exact, appRule]), timeout: .seconds(1))
  #expect(session.receive(leader, at: .zero, frontmostBundleIdentifier: nil) == .exact("exact"))
  #expect(session.receiveDecision(leader, at: .zero, frontmostBundleIdentifier: "app").disposition == .passThrough)

  var overwritten = Triggers.SequenceSession(matcher: .init(rules: [leaderRule, exact, ordinary]), timeout: .seconds(1))
  let prefix = overwritten.receiveDecision(leader, at: .zero, frontmostBundleIdentifier: nil)
  #expect(prefix.match == .partial)
  #expect(prefix.disposition == .passThrough)
}

@Test func `held leader can start another continuation after A completed match`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "ab", signature: leader, continuation: [b], leaderKey: true),
    .init(workflowID: "ac", signature: leader, continuation: [c], leaderKey: true),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receiveDecision(leader, at: .zero, frontmostBundleIdentifier: nil).disposition == .suppress)
  #expect(session.receiveRepeat(leader, frontmostBundleIdentifier: nil).match == .noMatch)
  #expect(session.receive(b, at: .milliseconds(50), frontmostBundleIdentifier: nil) == .exact("ab"))
  #expect(session.release(keyCode: b.keyCode) == .suppress)
  #expect(session.receive(c, at: .milliseconds(90), frontmostBundleIdentifier: nil) == .exact("ac"))
  #expect(session.release(keyCode: leader.keyCode) == .suppress)
  #expect(session.receive(b, at: .milliseconds(100), frontmostBundleIdentifier: nil) == .noMatch)
}

@Test(arguments: [99, 100])
func `timed leader release allows only A brief continuation`(milliseconds: Int) {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "ab", signature: leader, continuation: [b], leaderKey: true),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(leader, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.releaseDecision(keyCode: leader.keyCode, at: .milliseconds(50)).disposition == .suppress)
  #expect(session.receive(b, at: .milliseconds(50 + milliseconds), frontmostBundleIdentifier: nil)
    == (milliseconds < 100 ? .exact("ab") : .noMatch))
  #expect(session.receive(b, at: .milliseconds(200), frontmostBundleIdentifier: nil) == .noMatch)
}

@Test func `leader does not survive mismatch or scope changes`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "ab", signature: leader, continuation: [b], leaderKey: true),
    .init(workflowID: "c", signature: c),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(leader, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(c, at: .milliseconds(10), frontmostBundleIdentifier: nil) == .exact("c"))
  #expect(session.receive(b, at: .milliseconds(20), frontmostBundleIdentifier: nil) == .noMatch)
  #expect(session.receive(leader, at: .milliseconds(30), frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(b, at: .milliseconds(40), frontmostBundleIdentifier: "other") == .noMatch)
  #expect(session.release(keyCode: leader.keyCode) == .suppress)
}
