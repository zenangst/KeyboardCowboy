import Carbon
import KeyboardTriggers
import Testing

private typealias Triggers = KeyboardTriggers
private let a = Triggers.Signature(keyCode: 0, flags: 0)
private let b = Triggers.Signature(keyCode: 1, flags: 0)
private let c = Triggers.Signature(keyCode: 2, flags: 0)

@Test(arguments: [false, true])
func `early modifier change retries at the root but suppresses only in the original app`(switchApp: Bool) {
  let shifted = Triggers.Signature(keyCode: c.keyCode, flags: CGEventFlags.maskShift.rawValue)
  var session = Triggers.OriginalKeyboardSession(rules: [
    .init(workflowID: "held", signature: a, continuation: [b], allowRepeat: false, holdDuration: .milliseconds(100)),
    .init(workflowID: "root", signature: shifted, passthrough: true, allowRepeat: false),
  ])
  #expect(session.keyDown(a, isRepeat: false, bundle: "first", at: .zero).match == .partial)

  let decision = session.keyDown(
    shifted, isRepeat: false, bundle: switchApp ? "second" : "first", at: .milliseconds(50),
  )
  #expect(decision.match == .exact("root"))
  #expect(decision.disposition == (switchApp ? .passThrough : .suppress))
  #expect(decision.replayTaps.isEmpty)
  #expect(!session.hasHeldPrefix && !session.hasPendingPrefix)
}

@Test func `review requires a suppressing owner in the winning scope and an exact ending`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "owner", signature: a, disallowedBundleIdentifiers: ["excluded"], continuation: [c]),
    .init(workflowID: "leaf", signature: a, continuation: [b, c], requiresOwnedPrefix: true),
    .init(
      workflowID: "blocked",
      signature: a,
      allowedBundleIdentifiers: ["reserved"],
      continuation: [c],
      isAvailable: false,
    ),
    .init(
      workflowID: "observer",
      signature: a,
      allowedBundleIdentifiers: ["passive"],
      continuation: [c],
      passthrough: true,
    ),
    .init(workflowID: "winner", signature: a, allowedBundleIdentifiers: ["shadowed"], continuation: [b, c]),
  ])
  #expect(matcher.canReach("leaf", path: [a, b, c], frontmostBundleIdentifier: nil))
  #expect(!matcher.canReach("leaf", path: [a, b], frontmostBundleIdentifier: nil))
  for bundle in ["excluded", "reserved", "passive", "shadowed"] {
    #expect(!matcher.canReach("leaf", path: [a, b, c], frontmostBundleIdentifier: bundle))
  }
}

private func siblingPaths(control: Bool, key: (Int, CGEventFlags) -> Triggers.Signature) -> [[Triggers.Signature]] {
  control ? [
    [key(kVK_ANSI_U, .maskControl)], [key(kVK_ANSI_S, .maskControl)], [key(kVK_ANSI_A, .maskControl)],
    [key(kVK_ANSI_N, .maskControl)], [key(kVK_ANSI_D, []), key(kVK_ANSI_D, [])], [
      key(kVK_ANSI_C, []),
      key(kVK_ANSI_D, []),
    ],
    [key(kVK_ANSI_S, [])], [key(kVK_ANSI_U, [])], [key(kVK_ANSI_A, [])], [key(kVK_ANSI_L, .maskControl)],
    [key(kVK_ANSI_KeypadPlus, .maskNumericPad)], [key(kVK_ANSI_Comma, []), key(kVK_ANSI_R, [])],
  ] : [
    [key(kVK_ANSI_P, .maskShift)], [key(kVK_ANSI_W, [])], [key(kVK_ANSI_E, [])],
    [key(kVK_ANSI_Slash, .maskSecondaryFn), key(kVK_ANSI_W, .maskSecondaryFn)], [
      key(kVK_ANSI_Slash, []),
      key(kVK_ANSI_G, []),
    ],
  ]
}

@Test(arguments: [false, true])
func `timed modifier transitions distinguish every scoped sibling from global fallback`(control: Bool) {
  func key(_ code: Int, _ flags: CGEventFlags = []) -> Triggers.Signature {
    .init(keyCode: UInt16(code), flags: flags.union(.maskNonCoalesced).rawValue)
  }
  let root = key(kVK_Space, control ? .maskControl : .maskSecondaryFn)
  let paths = siblingPaths(control: control, key: key)
  let selected = control ? 10 : 0
  let rules = paths.enumerated().flatMap { index, path in
    [
      Triggers.Rule(workflowID: "fallback", signature: root, continuation: path),
      Triggers.Rule(
        workflowID: "selected",
        signature: root,
        allowedBundleIdentifiers: ["app"],
        continuation: path,
        holdDuration: control && index == 4 ? nil : .milliseconds(57),
        keepLastPartialMatch: control && index < 3,
        isAvailable: index == selected,
      ),
    ]
  }
  let matcher = Triggers.Matcher(rules: rules)
  for (index, path) in paths.enumerated() {
    var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1), replayEarlyRollover: true)
    #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: "app") == .partial)
    session.modifiersChanged(flags: path[0].flags, at: .milliseconds(57))
    for (offset, stroke) in path.enumerated() {
      let decision = session.receiveDecision(
        stroke,
        at: .milliseconds(57 * (offset + 1)),
        frontmostBundleIdentifier: "app",
      )
      #expect(decision.disposition == .suppress && decision.replayTaps.isEmpty)
      if offset + 1 < path.count {
        #expect(decision.match == .partial)
      } else { #expect(decision.match == (index == selected ? .exact("selected") : .unavailable)) }
    }
    if control, let terminal = path.last {
      _ = session.releaseDecision(keyCode: terminal.keyCode, at: .milliseconds(115))
      #expect(session.pendingChordCount == (index < 3 ? 1 : 0))
    }
    #expect(session.releaseDecision(keyCode: root.keyCode, at: .milliseconds(120)).replayTaps.isEmpty)
    #expect(session.pendingChordCount == 0)
  }
  var interrupted = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(interrupted.receive(root, at: .zero, frontmostBundleIdentifier: "app") == .partial)
  interrupted.modifiersChanged(flags: 0, at: .milliseconds(56))
  #expect(interrupted.receive(paths[selected][0], at: .milliseconds(57), frontmostBundleIdentifier: "app") == .noMatch)
}

@Test(arguments: ["held", "released", "focus", "expired", "second"], [true, false])
func `retained control leaves require the original hold`(scenario: String, available: Bool) {
  let root = Triggers.Signature(keyCode: a.keyCode, flags: CGEventFlags.maskControl.rawValue)
  let matcher = Triggers.Matcher(rules: [
    .init(
      workflowID: "reserved",
      signature: root,
      allowedBundleIdentifiers: ["app"],
      continuation: [b],
      allowRepeat: false,
      holdDuration: .milliseconds(57),
      keepLastPartialMatch: true,
      isAvailable: available,
    ),
    .init(
      workflowID: "text",
      signature: root,
      allowedBundleIdentifiers: ["app"],
      continuation: [c],
      holdDuration: .milliseconds(57),
    ),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: "app") == .partial)
  #expect(session
    .receive(b, at: .milliseconds(57), frontmostBundleIdentifier: "app") ==
    (available ? .exact("reserved") : .unavailable))
  #expect(session.receiveRepeat(b, frontmostBundleIdentifier: "app").match == .noMatch)
  #expect(session.releaseDecision(keyCode: b.keyCode, at: .milliseconds(58)).disposition == .suppress)
  if scenario == "released" { #expect(session.release(keyCode: a.keyCode) == .suppress) }
  if scenario == "second" {
    #expect(session
      .receive(b, at: .milliseconds(58), frontmostBundleIdentifier: "app") ==
      (available ? .exact("reserved") : .unavailable))
    session.modifiersChanged(flags: 0, at: .milliseconds(59))
  }
  if scenario == "focus" { session.invalidateMatchingContext() }
  let result = session.receive(
    c,
    at: scenario == "expired" ? .seconds(2) : .milliseconds(59),
    frontmostBundleIdentifier: "app",
  )
  #expect(result == (scenario == "held" ? .exact("text") : .noMatch))
}

@Test(arguments: [56, 57])
func `timed release replays only an early tap once`(milliseconds: Int) {
  let root = Triggers.Signature(keyCode: 0, flags: 0x800000)
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "leaf", signature: root, continuation: [b]),
    .init(workflowID: "owner", signature: root, continuation: [c], holdDuration: .milliseconds(57), isAvailable: false),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  let release = session.releaseDecision(keyCode: root.keyCode, at: .milliseconds(milliseconds))
  #expect(release.disposition == .suppress)
  #expect(release.replayTaps == (milliseconds < 57 ? [root] : []))
  #expect(session.releaseDecision(keyCode: root.keyCode, at: .milliseconds(milliseconds)).replayTaps.isEmpty)
  #expect(session.receive(b, at: .seconds(1), frontmostBundleIdentifier: nil) == .noMatch)
}

@Test(arguments: ["early", "ready", "release", "cancel", "focus"])
func `nested timed partial transfers ownership and restarts the deadline`(scenario: String) {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "nested", signature: a, continuation: [b, c], holdDuration: .milliseconds(57)),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  let next = session.receiveDecision(b, at: .milliseconds(57), frontmostBundleIdentifier: nil)
  #expect(next.match == .partial && next.replayTaps == [a])
  #expect(session.releaseDecision(keyCode: a.keyCode, at: .milliseconds(58)).replayTaps.isEmpty)
  if scenario == "release" {
    #expect(session.releaseDecision(keyCode: b.keyCode, at: .milliseconds(113)).replayTaps == [b])
  }
  if scenario == "cancel" { session.cancelHold() }
  let result = session.receive(
    c,
    at: .milliseconds(scenario == "early" ? 113 : 114),
    frontmostBundleIdentifier: scenario == "focus" ? "other" : nil,
  )
  #expect(result == (scenario == "ready" ? .exact("nested") : .noMatch))
  #expect(session.releaseDecision(keyCode: b.keyCode, at: .milliseconds(115)).replayTaps.isEmpty)
}

private func ownedLeafMatcher() -> Triggers.Matcher {
  Triggers.Matcher(rules: [
    .init(workflowID: "standalone", signature: c),
    .init(workflowID: "fallback", signature: a, continuation: [b, c]),
    .init(
      workflowID: "owner",
      signature: a,
      allowedBundleIdentifiers: ["app"],
      continuation: [c],
      holdDuration: .milliseconds(57),
    ),
    .init(
      workflowID: "leaf",
      signature: a,
      allowedBundleIdentifiers: ["app"],
      continuation: [b, c],
      allowRepeat: false,
      holdDuration: .milliseconds(57),
      requiresOwnedPrefix: true,
    ),
  ])
}

@Test(arguments: ["early", "ready", "late", "released", "focus", "unavailable", "noOwner", "untimed"])
func `a second deadline can gate an owned leaf without transferring its root`(scenario: String) {
  let matcher = ownedLeafMatcher()
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1), replayEarlyRollover: true)
  let root = session.receiveDecision(
    a,
    at: .zero,
    frontmostBundleIdentifier: "app",
    canRunWorkflow: { $0 != "owner" || scenario != "noOwner" },
  )
  if scenario == "noOwner" {
    #expect(root.match == .noMatch && root.disposition == .passThrough)
    return
  }
  #expect(root.match == .partial)
  let start = Duration.milliseconds(93)
  let second = session.receiveDecision(b, at: start, frontmostBundleIdentifier: "app")
  #expect(second.match == .partial && second.replayTaps.isEmpty && session.heldPrefixSignature == a)
  // Model a host that tracks the second key separately, not a new prefix owner.
  var deadline: Duration? = start + (scenario == "untimed" ? .zero : .milliseconds(57))
  if scenario == "released" {
    let up = session.releaseDecision(keyCode: b.keyCode, at: start + .milliseconds(10))
    #expect(up.disposition == .suppress && up.replayTaps.isEmpty)
    deadline = nil
  }
  let elapsed = ["early": 56, "late": 58, "untimed": 1][scenario] ?? 57
  let now = start + .milliseconds(elapsed)
  let end = session
    .receiveDecision(c, at: now, frontmostBundleIdentifier: scenario == "focus" ? "other" : "app") { id in
      id != "leaf" || (scenario != "unavailable" && deadline.map { now >= $0 } == true)
    }
  if scenario == "focus" {
    // The host must cancel the old sequence; the new app resolves this as a fresh key.
    #expect(end.match == .exact("standalone"))
  } else {
    let allowed = ["ready", "late", "untimed"].contains(scenario)
    #expect(end.match == (allowed ? .exact("leaf") : .unavailable))
    #expect(end.disposition == .suppress && end.replayTaps.isEmpty)
    #expect(session.receiveRepeat(c, frontmostBundleIdentifier: "app").match == .noMatch)
  }
}

@Test func `early continuation retries at the root and held continuation matches at threshold`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "held", signature: a, continuation: [b], holdDuration: .seconds(2)),
    .init(workflowID: "plain", signature: b),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(b, at: .milliseconds(1999), frontmostBundleIdentifier: nil) == .exact("plain"))
  #expect(session.release(keyCode: a.keyCode) == .suppress)
  #expect(session.receive(a, at: .seconds(3), frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(b, at: .seconds(5), frontmostBundleIdentifier: nil) == .exact("held"))
}

@Test func `held wildcard completes at threshold without A hold deadline`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "held", signature: a, endsWithAnyKey: true, holdDuration: .seconds(2)),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receive(b, at: .milliseconds(1999), frontmostBundleIdentifier: nil) == .noMatch)
  #expect(session.release(keyCode: a.keyCode) == .suppress)
  #expect(session.receive(a, at: .seconds(3), frontmostBundleIdentifier: nil) == .partial)
  let finish = session.receiveDecision(c, at: .seconds(5), frontmostBundleIdentifier: nil)
  #expect(finish.match == .exact("held"))
  #expect(finish.holdDeadline == nil)
}

@Test(arguments: ["release", "modifier", "timeout", "app", "reset"])
func `held prefix cannot finish after invalidation`(reason: String) {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "held", signature: a, continuation: [b, c], holdDuration: .seconds(1)),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receive(a, at: .zero, frontmostBundleIdentifier: nil) == .partial)
  #expect(session.receiveRepeat(a, frontmostBundleIdentifier: nil).disposition == .suppress)
  #expect(session.receive(b, at: .seconds(1), frontmostBundleIdentifier: nil) == .partial)
  let time: Duration = reason == "timeout" ? .seconds(3) : .seconds(2)
  switch reason {
  case "release": #expect(session.release(keyCode: b.keyCode) == .suppress)
  case "modifier": session.cancelHold()
  case "reset": session.reset()
  default: break
  }
  #expect(session.receive(c, at: time, frontmostBundleIdentifier: reason == "app" ? "other" : nil) == .noMatch)
}

@Test func `passthrough prefix does not require A hold`() {
  let matcher = Triggers.Matcher(rules: [
    .init(workflowID: "plain", signature: a, continuation: [b], passthrough: true, holdDuration: .seconds(1)),
  ])
  var session = Triggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
  #expect(session.receiveDecision(a, at: .zero, frontmostBundleIdentifier: nil).disposition == .passThrough)
  #expect(session.release(keyCode: a.keyCode) == .passThrough)
  #expect(session.receive(b, at: .milliseconds(10), frontmostBundleIdentifier: nil) == .exact("plain"))
}
