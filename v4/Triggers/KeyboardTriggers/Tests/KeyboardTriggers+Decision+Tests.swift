import CoreGraphics
import KeyboardTriggers
import Testing

private typealias Triggers = KeyboardTriggers
private let a = Triggers.Signature(keyCode: 0, flags: 0)
private let b = Triggers.Signature(keyCode: 1, flags: 0)
private let c = Triggers.Signature(keyCode: 2, flags: 0)

@Test func `busy probes pair mapped releases without consuming the live prefix`() {
  var live = Triggers.SequenceSession(matcher: .init(rules: [
    .init(workflowID: "sequence", signature: a, continuation: [b]),
  ]), timeout: .seconds(1))
  #expect(live.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  var probe = live
  #expect(probe.receiveDecision(b, at: .zero, frontmostBundleIdentifier: nil).disposition == .suppress)
  #expect(probe.release(keyCode: b.keyCode) == .suppress)
  #expect(probe.receiveDecision(c, at: .zero, frontmostBundleIdentifier: nil).disposition == .passThrough)
  #expect(probe.release(keyCode: c.keyCode) == .passThrough)
  #expect(live.pendingChordCount == 1)
  #expect(live.receive(b, at: .zero, frontmostBundleIdentifier: nil) == .exact("sequence"))
}

@Test func `a saved unavailable terminal below an intermediate prefix cannot escape to a standalone action`() {
  var session = Triggers.SequenceSession(matcher: .init(rules: [
    .init(workflowID: "available", signature: a, continuation: [b]),
    .init(workflowID: "blocked", signature: a, continuation: [c, b], isAvailable: false),
    .init(workflowID: "standalone", signature: b),
  ]), timeout: .seconds(1))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(c, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(b, at: .zero, frontmostBundleIdentifier: nil) == .unavailable)
  #expect(session.pendingChordCount == 0)
}

@Test func `app scope beats global mode at start leaf and retry including unavailable winners`() {
  let app = "example.editor"
  let rules: [Triggers.Rule] = [
    .init(workflowID: "global-leaf", signature: a, modeIDs: ["m"], continuation: [b]),
    .init(workflowID: "global-root", signature: a, modeIDs: ["m"]),
    .init(workflowID: "app-leaf", signature: a, allowedBundleIdentifiers: [app], continuation: [b]),
    .init(workflowID: "global-retry", signature: c, modeIDs: ["m"]),
    .init(workflowID: "app-retry", signature: c, allowedBundleIdentifiers: [app]),
  ]
  var session = Triggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
  func down(_ key: Triggers.Signature, denying id: String? = nil) -> Triggers.Decision {
    session.receiveDecision(
      key,
      at: .zero,
      frontmostBundleIdentifier: app,
      enabledModeIDs: ["m"],
      canRunWorkflow: { $0 != id },
    )
  }
  #expect(down(a).match == .partial)
  #expect(down(b).match == .exact("app-leaf"))
  #expect(down(a).match == .partial)
  #expect(down(c).match == .exact("app-retry"))
  #expect(down(a).match == .partial)
  #expect(down(b, denying: "app-leaf").match == .unavailable)
  #expect(down(a, denying: "app-leaf").disposition == .passThrough)
  #expect(down(a).match == .partial)
  #expect(down(c, denying: "app-retry").match == .noMatch)
}

@Test(arguments: [false, true])
func `retained global prefix follows focus only while its required modifier stays held`(scoped: Bool) {
  let fn = CGEventFlags.maskSecondaryFn.rawValue
  let root = Triggers.Signature(keyCode: 0, flags: fn)
  let g = Triggers.Signature(keyCode: 5, flags: fn)
  let x = Triggers.Signature(keyCode: 7, flags: fn)
  let apps: Set<String> = scoped ? ["first"] : []
  var session = Triggers.SequenceSession(matcher: .init(rules: [
    .init(
      workflowID: "open",
      signature: root,
      allowedBundleIdentifiers: apps,
      continuation: [g],
      retainWhileModifierHeld: true,
    ),
    .init(
      workflowID: "next",
      signature: root,
      allowedBundleIdentifiers: apps,
      continuation: [x],
      retainWhileModifierHeld: true,
    ),
    .init(
      workflowID: "new-scope",
      signature: root,
      allowedBundleIdentifiers: ["second"],
      modeIDs: ["m"],
      continuation: [x],
      retainWhileModifierHeld: true,
    ),
    .init(workflowID: "standalone", signature: x),
  ]), timeout: .seconds(1))
  #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: "first") == .partial)
  #expect(session.receive(g, at: .zero, frontmostBundleIdentifier: "first") == .exact("open"))
  #expect(session.release(keyCode: g.keyCode) == .suppress)
  session.invalidateMatchingContext()
  #expect(session
    .receive(x, at: .seconds(5), frontmostBundleIdentifier: "second", enabledModeIDs: ["m"]) ==
    .exact(scoped ? "standalone" : "new-scope"))
  session.modifiersChanged(flags: 0)
  #expect(session.release(keyCode: x.keyCode) == .suppress)
  #expect(session.receive(x, at: .seconds(6), frontmostBundleIdentifier: "second") == .exact("standalone"))
}

@Test(arguments: [false, true])
func `a retained prefix ends on a miss or newly unavailable child`(revoke: Bool) {
  let fn = CGEventFlags.maskSecondaryFn.rawValue
  let root = Triggers.Signature(keyCode: 0, flags: fn)
  let leaf = Triggers.Signature(keyCode: 1, flags: fn)
  let other = Triggers.Signature(keyCode: 2, flags: fn)
  var session = Triggers.SequenceSession(matcher: .init(rules: [
    .init(workflowID: "leaf", signature: root, continuation: [leaf], retainWhileModifierHeld: true),
    .init(workflowID: "standalone", signature: other),
  ]), timeout: .seconds(1))
  #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(leaf, at: .zero, frontmostBundleIdentifier: nil) == .exact("leaf"))
  let next = session.receiveDecision(
    revoke ? leaf : other,
    at: .zero,
    frontmostBundleIdentifier: "changed",
    canRunWorkflow: { $0 != "leaf" },
  )
  #expect(next.match == (revoke ? .unavailable : .exact("standalone")))
  #expect(next.disposition == .suppress && session.pendingChordCount == 0)
}

@Test func `modifierless prefix does not retain after success`() {
  var session = Triggers.SequenceSession(matcher: .init(rules: [
    .init(workflowID: "leaf", signature: a, continuation: [b], retainWhileModifierHeld: true),
  ]), timeout: .seconds(1))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(b, at: .zero, frontmostBundleIdentifier: nil) == .exact("leaf"))
  #expect(session.pendingChordCount == 0)
}

@Test func `releasing the prefix modifier before the first leaf permits its saved plain key once`() {
  let root = Triggers.Signature(keyCode: a.keyCode, flags: CGEventFlags.maskSecondaryFn.rawValue)
  var session = Triggers.SequenceSession(matcher: .init(rules: [
    .init(workflowID: "plain", signature: root, continuation: [b], retainWhileModifierHeld: true),
  ]), timeout: .seconds(1))
  #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  session.modifiersChanged(flags: 0)
  #expect(session.receive(b, at: .zero, frontmostBundleIdentifier: nil) == .exact("plain"))
  #expect(session.pendingChordCount == 0)
}

@Test func `an owned prefix consumes an unavailable leaf but retries a genuine miss in root scope`() {
  let app = "example.editor"
  let blocked = Triggers.Rule(
    workflowID: "unapproved",
    signature: a,
    allowedBundleIdentifiers: [app],
    continuation: [c],
    isAvailable: false,
  )
  let roots: [Triggers.Rule] = [
    .init(workflowID: "global", signature: c),
    .init(workflowID: "local", signature: c, allowedBundleIdentifiers: [app]),
  ]
  var session = Triggers.SequenceSession(matcher: .init(rules: roots + [blocked]), timeout: .seconds(1))
  #expect(session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: app).disposition == .passThrough)
  let shadowed = Triggers.Rule(workflowID: "shadowed", signature: a, continuation: [c])
  session = .init(matcher: .init(rules: [shadowed, blocked]), timeout: .seconds(1))
  #expect(session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: app).disposition == .passThrough)
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  session = .init(
    matcher: .init(rules: roots + [
      shadowed,
      .init(workflowID: "available", signature: a, allowedBundleIdentifiers: [app], continuation: [b]),
      blocked,
    ]),
    timeout: .seconds(1),
  )
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: app) == .partial)
  let leaf = session.receiveDecision(c, at: .zero, frontmostBundleIdentifier: app)
  #expect(leaf.match == .unavailable && leaf.disposition == .suppress && session.pendingChordCount == 0)
  let repeatEdge = session.receiveRepeat(c, frontmostBundleIdentifier: app)
  #expect(repeatEdge.match == .noMatch && repeatEdge.disposition == .suppress)
  session.invalidateMatchingContext()
  #expect(session.release(keyCode: c.keyCode) == .suppress)
  #expect(session.receive(c, at: .zero, frontmostBundleIdentifier: app) == .exact("local"))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(c, at: .zero, frontmostBundleIdentifier: nil) == .exact("shadowed"))
}

@Test(arguments: [false, true])
func `matched keys use the rule passthrough policy`(passthrough: Bool) {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "sequence", signature: a, continuation: [b], passthrough: passthrough),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  let prefix = session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: nil)
  let completion = session.receiveDecision(b, at: .zero, frontmostBundleIdentifier: nil)
  #expect(prefix.match == .partial)
  #expect(completion.match == .exact("sequence"))
  #expect([prefix.disposition, completion.disposition] == Array(
    repeating: passthrough ? .passThrough : .suppress,
    count: 2,
  ))
}

@Test func `each key uses the winning rule and mismatch uses the fresh match`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "ab", signature: a, continuation: [b]),
    .init(workflowID: "ac", signature: a, continuation: [c], passthrough: true),
    .init(workflowID: "standalone-a", signature: a, allowedBundleIdentifiers: ["com.example"]),
    .init(workflowID: "standalone-a-global", signature: a, modeIDs: ["mode"], passthrough: true),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: nil).disposition == .passThrough)
  let completion = session.receiveDecision(b, at: .zero, frontmostBundleIdentifier: nil)
  #expect(completion.match == .exact("ab"))
  #expect(completion.disposition == .suppress)

  let unmatched = session.receiveDecision(b, at: .zero, frontmostBundleIdentifier: nil)
  #expect(unmatched.match == .noMatch)
  #expect(unmatched.disposition == .passThrough)

  _ = session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: nil)
  let restart = session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: nil)
  #expect(restart.match == .partial)
  #expect(restart.disposition == .passThrough)

  let standalone = session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: "com.example")
  #expect(standalone.match == .exact("standalone-a"))
  #expect(standalone.disposition == .suppress)
  let mode = session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: "com.example", enabledModeIDs: ["mode"])
  #expect(mode.match == .exact("standalone-a"))
  #expect(mode.disposition == .suppress)
}
