@testable import KeyboardTriggers
import Testing

private typealias Rule = KeyboardTriggers.Rule
private let root = KeyboardTriggers.Signature(keyCode: 49, flags: 0x800100)
private let middle = KeyboardTriggers.Signature(keyCode: 45, flags: 0x800100)
private let leaf = KeyboardTriggers.Signature(keyCode: 35, flags: 0x800100)
private let source = "org.example.Source"
private let target = "org.example.Target"

@Test func `both repeat commands are excluded and unsupported matches clear the previous chord`() {
  let matcher = KeyboardTriggers.Matcher(rules: [
    Rule(workflowID: "first", signature: root),
    Rule(workflowID: "held", signature: middle, holdDuration: .seconds(1)),
  ])
  var history = KeyboardTriggers.LastChordSimulation(
    matcher: matcher,
    repeatWorkflowIDs: ["repeatWorkflow", "repeatChord"],
  )
  history.record(.exact("first"), path: [root], app: source)
  for id in ["repeatWorkflow", "repeatChord"] {
    history.record(.exact(id), path: [leaf], app: source)
    #expect(history.resolve(app: source, approved: { _ in true }) == "first")
  }
  history.record(.exact("held"), path: [middle], app: source)
  #expect(history.resolve(app: source, approved: { _ in true }) == nil)
}

@Test(arguments: [[], [middle, leaf]])
func `last chord resolves the current app and mode without changing history`(suffix: [KeyboardTriggers.Signature]) {
  let path = [root] + suffix
  let matcher = KeyboardTriggers.Matcher(rules: [
    Rule(workflowID: "global", signature: root, continuation: suffix),
    Rule(workflowID: "local", signature: root, allowedBundleIdentifiers: [target], continuation: suffix),
    Rule(
      workflowID: "modal",
      signature: root,
      allowedBundleIdentifiers: [target],
      modeIDs: ["edit"],
      continuation: suffix,
    ),
  ])
  var history = KeyboardTriggers.LastChordSimulation(matcher: matcher, repeatWorkflowIDs: ["repeat"])
  #expect(history.resolve(app: source, approved: { _ in true }) == nil)
  history.record(.exact("global"), path: path, app: source)
  for match in [KeyboardTriggers.SequenceMatch.partial, .noMatch, .unavailable, .exact("repeat")] {
    history.record(match, path: [leaf], app: target)
  }
  #expect(history.resolve(app: target, approved: { _ in true }) == "local")
  #expect(history.resolve(app: target, modes: ["edit"], approved: { _ in true }) == "modal")
  #expect(history.resolve(app: target, approved: { $0 == "global" }) == nil)
  #expect(history.resolve(app: source, approved: { _ in true }) == "global")
}

@Test(arguments: ["missing", "blocked", "repeat", "timed", "release", "wildcard", "passthrough", "unowned"])
func `a sequence never retries its final key as a standalone command`(scenario: String) {
  var rules = [
    Rule(workflowID: "original", signature: root, allowedBundleIdentifiers: [source], continuation: [leaf]),
    Rule(workflowID: "unrelated", signature: leaf),
  ]
  if scenario != "missing" {
    rules.append(Rule(
      workflowID: "candidate", signature: root, allowedBundleIdentifiers: [target],
      continuation: scenario == "wildcard" ? [] : [leaf], endsWithAnyKey: scenario == "wildcard",
      passthrough: scenario == "passthrough", holdDuration: scenario == "timed" ? .milliseconds(100) : nil,
      releaseAfter: scenario == "release" ? .zero : nil, isAvailable: scenario != "blocked",
      requiresOwnedPrefix: scenario == "unowned",
    ))
  }
  var history = KeyboardTriggers.LastChordSimulation(
    matcher: .init(rules: rules),
    repeatWorkflowIDs: scenario == "repeat" ? ["candidate"] : [],
  )
  history.record(.exact("original"), path: [root, leaf], app: source)
  #expect(history.resolve(app: source, approved: { _ in true }) == "original")
  #expect(history.resolve(app: target, approved: { _ in true }) == nil)
}
