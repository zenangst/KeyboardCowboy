@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: [
  "stable",
  "sourceDenied",
  "sourceRevoked",
  "sourceChanged",
  "rangeMoved",
  "sourceRelaunch",
  "destinationDenied",
  "destinationRevoked",
  "destinationRelaunch",
  "wrongField",
  "swapped",
  "lateReadonly",
  "otherSource",
])
func `read only selection handoff keeps source and destination evidence independent`(_ fault: String) throws {
  let queue = DispatchQueue(label: "ReadOnlySearch")
  try queue.sync {
    let origin = Fixture(), target = Fixture()
    let source = try AXS.Session(pid: 42, transport: origin, timeout: 1, queue: queue, request: .init())
    let destination = try AXS.Session(pid: 43, transport: target, timeout: 1, queue: queue, request: .init())
    defer { source.invalidate(); destination.invalidate() }
    target.sharedWindow = true
    target.owners = [target.second: 43, target.first: 43, target.nested: 43]
    origin.textField = origin.nested
    origin.sourceSelection = "e\u{301}😀"
    target.textField = target.nested
    let sourceWindow = try #require(try source.focusedWindow())
    let targetWindow = try #require(try destination.focusedWindow())
    let before = try #require(try destination.textFocus(in: targetWindow))
    // The modeled command supplies a handle independently of the current focused field.
    target.hitPoint = .zero
    let expected = try destination.element(at: .zero)
    let evidence = HandoffEvidence(fault)
    evidence.observe(origin, target)
    func inspect() throws -> Bool {
      guard let captured = try source.textFocus(
        in: sourceWindow,
        capturingSelection: true,
        isCurrent: evidence.sourceCurrent,
      )
      else { return false }

      if fault == "sourceChanged" { origin.sourceSelection = "a\u{301}😀" }
      if fault == "otherSource" { origin.textField = AXS.Handle() }
      if fault == "rangeMoved" { origin.selectedRange.location += 1 }
      guard try source.matchesSelectionSearch(after: captured, menuSucceeded: false, isCurrent: evidence.sourceCurrent)
      else { return false }

      target.textField = fault == "wrongField" ? AXS.Handle() : target.first
      target.searchValue = ""
      target.settableAttributes[kAXSelectedTextAttribute] = true
      return try destination.newEmptySearchField(after: before, expectedField: expected) {
        evidence.sourceCurrent() && evidence.targetAllowed && evidence.targetGeneration == 1
      } != nil
    }
    try evidence.check(inspect())
    #expect(origin.searchWrites.isEmpty && target.searchWrites.isEmpty && origin.pressedHandles.isEmpty && target
      .pressedHandles.isEmpty)
  }
}

private final class HandoffEvidence {
  let fault: String
  var sourceAllowed: Bool, targetAllowed: Bool
  var sourceGeneration = 1, targetGeneration = 1, selectionReads = 0, valueReads = 0
  init(_ fault: String) {
    self.fault = fault
    sourceAllowed = fault != "sourceDenied"
    targetAllowed = fault != "destinationDenied"
  }

  func observe(_ origin: Fixture, _ target: Fixture) {
    origin.attributeOverride = { [self] name, _ in
      if name == kAXSelectedTextAttribute {
        selectionReads += 1
        if fault == "sourceRevoked" { sourceAllowed = false }
      }
      return nil
    }
    target.attributeOverride = { [self, unowned target] name, _ in
      if name == kAXValueAttribute {
        valueReads += 1
        if fault == "destinationRevoked" { targetAllowed = false }
        if fault == "destinationRelaunch" { targetGeneration += 1 }
        if fault == "sourceRelaunch" { sourceGeneration += 1 }
        if fault == "swapped" { target.textField = target.nested }
        if fault == "lateReadonly" { target.settableAttributes[kAXSelectedTextAttribute] = false }
        return .string("")
      }
      return nil
    }
  }

  func sourceCurrent() -> Bool { sourceAllowed && sourceGeneration == 1 }
  func check(_ ready: Bool) {
    #expect(ready == (fault == "stable"))
    if fault == "sourceDenied" { #expect(selectionReads == 0) }
    if fault == "sourceRevoked" { #expect(selectionReads == 1) }
    if fault == "otherSource" { #expect(selectionReads == 2 && valueReads == 0) }
    let destinationFailed = [
      "sourceDenied", "sourceRevoked", "sourceChanged", "rangeMoved", "destinationDenied", "wrongField",
    ].contains(fault)
    if destinationFailed {
      #expect(valueReads == 0)
    }
  }
}

@Test(arguments: [
  "owned",
  "sourceChanged",
  "sourceRelaunch",
  "destinationRelaunch",
  "wrongPID",
  "noConsent",
  "foreignFieldPID",
  "foreignWindowPID",
  "readbackPID",
  "unownedSearch",
  "foreignSnapshot",
  "wrongWindow",
  "systemFocus",
  "occupied",
  "normalized",
  "readbackRelaunch",
  "readbackFocus",
  "revoked",
  "missingReadback",
])
func `cross application search requires independent destination evidence through readback`(_ scenario: String) throws {
  let queue = DispatchQueue(label: "HandoffFixture")
  try queue.sync {
    let fixture = Fixture()
    fixture.sharedWindow = true
    let source = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    let destination = try AXS.Session(pid: 43, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { source.invalidate(); destination.invalidate() }
    let literal = "e\u{301}"
    fixture.textField = fixture.nested
    fixture.sourceSelection = literal
    let window = try #require(try source.focusedWindow())
    let selection = try #require(try source.textFocus(in: window, capturingSelection: true))
    if scenario == "sourceChanged" { fixture.sourceSelection = "other" }
    let stable = try source.matchesSelectionSearch(after: selection, menuSucceeded: false)
    let before = try prepareDestination(destination, fixture: fixture, scenario: scenario)
    let origin = (42, 1), target = (43, 1)
    let currentOrigin = scenario == "sourceRelaunch" ? (42, 2) : origin
    var front = scenario == "wrongPID" ? (44, 1) : scenario == "destinationRelaunch" ? (43, 2) : target
    var consent = scenario != "noConsent"
    fixture.attributeOverride = { [unowned fixture] name, _ in
      guard name == kAXValueAttribute, !fixture.searchWrites.isEmpty else { return nil }

      switch scenario {
      case "normalized": return .string("é")
      case "readbackRelaunch": front = (43, 2)
      case "readbackFocus": fixture.systemFocus = fixture.nested
      case "readbackPID": fixture.owners[fixture.first] = 42
      case "revoked": consent = false
      case "missingReadback": throw AXS.Failure(.noValue, operation: name)
      default: break
      }
      return nil
    }
    // A writable AXSearchField is not evidence of which command created it.
    let owned = scenario != "unownedSearch"
    if !owned { #expect(try destination.newEmptySearchField(after: before) != nil) }
    let result = try? destination.writeSearchText(literal, after: scenario == "foreignSnapshot" ? selection : before) {
      stable && consent && owned && currentOrigin == origin && front == target
    }
    #expect((result != nil) == (scenario == "owned"))
    checkWrite(fixture, scenario: scenario, literal: literal)
  }
}

private func prepareDestination(
  _ destination: AXS.Session, fixture: Fixture, scenario: String,
) throws -> AXS.Session.TextFocus {
  fixture.owners[fixture.second] = scenario == "foreignWindowPID" ? 42 : 43
  fixture.owners[fixture.first] = scenario == "foreignFieldPID" ? 42 : 43
  fixture.owners[fixture.nested] = 43
  let destinationWindow = try #require(try destination.focusedWindow())
  let before = try #require(try destination.textFocus(in: destinationWindow))
  fixture.textField = fixture.first
  fixture.searchValue = scenario == "occupied" ? "other" : ""
  fixture.settableAttributes[kAXSelectedTextAttribute] = true
  if scenario == "wrongWindow" { fixture.fieldWindow = fixture.nested }
  if scenario == "systemFocus" { fixture.systemFocus = fixture.nested }
  return before
}

private func checkWrite(_ fixture: Fixture, scenario: String, literal: String) {
  let attempted = [
    "owned",
    "normalized",
    "readbackRelaunch",
    "readbackFocus",
    "readbackPID",
    "revoked",
    "missingReadback",
  ].contains(scenario)
  #expect(fixture.searchWrites.map { Array($0.utf8) } == (attempted ? [Array(literal.utf8)] : []))
}

@Test(arguments: [false, true])
func `selection cannot follow another application on the same worker`(changeApplication: Bool) throws {
  let queue = DispatchQueue(label: "SelectionFixture")
  try queue.sync {
    let fixture = Fixture()
    fixture.sharedWindow = true
    fixture.textField = fixture.nested
    fixture.sourceSelection = "private"
    let source = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    let window = try #require(try source.focusedWindow())
    let focus = try #require(try source.textFocus(in: window, capturingSelection: true))
    source.invalidate()
    let destination = try AXS.Session(
      pid: changeApplication ? 43 : 42,
      transport: fixture,
      timeout: 1,
      queue: queue,
      request: .init(),
    )
    defer { destination.invalidate() }
    #expect(try destination.matchesSelectionSearch(after: focus, menuSucceeded: false) == !changeApplication)
    fixture.textField = fixture.first
    fixture.searchValue = ""
    fixture.settableAttributes[kAXSelectedTextAttribute] = true
    let result = try destination.transferSelectionToSearch(after: focus) { true }
    #expect((result == nil) == changeApplication)
    #expect(fixture.searchWrites == (changeApplication ? [] : ["private"]))
  }
}

@Test(arguments: ["match", "miss", "changed", "same", "secure", "window", "ordinary", "normalized", "uncaptured"])
func `selection search verifies without writing`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    fixture.sourceSelection = "e\u{301}"
    let source = try #require(try session.textFocus(in: window, capturingSelection: scenario != "uncaptured"))
    if scenario == "changed" { fixture.sourceSelection = "other" }
    let picked = !["miss", "changed"].contains(scenario)
    if picked, scenario != "same" { fixture.textField = fixture.first }
    if scenario == "window" { fixture.fieldWindow = fixture.nested }
    if scenario == "ordinary" { fixture.searchSubrole = "AXStandard" }
    fixture.secureField = scenario == "secure"
    fixture.searchValue = scenario == "normalized" ? "é" : "e\u{301}"
    #expect(try session.matchesSelectionSearch(after: source, menuSucceeded: picked) == ["match", "miss"]
      .contains(scenario))
    #expect(fixture.searchWrites.isEmpty)
  }
}

@Test func `text focus rejects another field in the same window and secure input`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.first
    let focus = try #require(try session.textFocus(in: window))
    #expect(try session.matchesTextFocus(focus, in: window))
    fixture.textField = fixture.nested
    #expect(try !session.matchesTextFocus(focus, in: window))
    fixture.textField = fixture.first
    fixture.secureField = true
    #expect(try session.textFocus(in: window) == nil)
    #expect(try !session.matchesTextFocus(focus, in: window))
  }
}
