@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(
  arguments: [
    "owned",
    "noGrant",
    "wrongSession",
    "occupied",
    "selection",
    "secure",
    "readonly",
    "partial",
    "normalized",
    "extra",
    "caret",
    "field",
    "window",
    "systemFocus",
    "revoked",
    "reusedField",
    "lateEdit",
    "missingValue",
  ],
  [false, true],
)
func `insertion readback cannot authorize a Return or identify a prompt`(_ scenario: String, typing: Bool) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.first
    fixture.searchValue = scenario == "occupied" ? "existing" : ""
    fixture.searchSubrole = "AXStandard"
    fixture.settableAttributes[kAXSelectedTextAttribute] = scenario != "readonly"
    if scenario == "selection" { fixture.selectedRange.length = 1 }
    let field = try #require(try session.focusedElementInApplication())
    let focus = try #require(try session.textFocus(in: window))
    let literal = "a😀e\u{301}"
    var recorded = [String]()
    // No real prompt adapter: session identity and a separate grant are injected, never inferred from AX.
    var prompt = scenario == "wrongSession" ? 2 : 1
    var grant = scenario != "noGrant"
    func matches(_ expected: String) throws -> Bool {
      try session.focusedWindow() == window && session.focusedElement() == field &&
        session.matchesTextFocus(focus, in: window) && session.isSettable(.selectedText, of: field) &&
        session.read(.textValue, of: field).utf8.elementsEqual(expected.utf8) &&
        session.read(.selectedTextRange, of: field) == NSRange(location: expected.utf16.count, length: 0)
    }
    func simulate() throws {
      if scenario == "secure" { fixture.secureField = true }
      var prefix = ""
      for chunk in typing ? literal.map(String.init) : [literal] {
        guard grant, prompt == 1, try matches(prefix) else { return }

        recorded.append(chunk)
        prefix += chunk
        fixture.searchValue = scenario == "partial" ? "" : prefix
        fixture.selectedRange.location = prefix.utf16.count
      }
      changeReadback(fixture, scenario: scenario, literal: literal)
      guard (try? matches(literal)) == true else { return }

      if scenario == "revoked" { grant = false }
      if scenario == "lateEdit" { fixture.searchValue = "other" }
      if scenario == "reusedField" {
        prompt += 1
        #expect(try matches(literal))
      }
      guard grant, prompt == 1, try matches(literal) else { return }

      recorded.append("Return")
    }
    try simulate()
    let chunks = typing ? literal.map(String.init) : [literal]
    if ["noGrant", "wrongSession", "occupied", "selection", "secure", "readonly"].contains(scenario) {
      #expect(recorded.isEmpty)
    } else if scenario == "partial" {
      #expect(recorded == [chunks[0]])
    } else {
      #expect(recorded == chunks + (scenario == "owned" ? ["Return"] : []))
    }
    #expect(fixture.searchWrites.isEmpty && fixture.pressedHandles.isEmpty)
  }
}

private func changeReadback(_ fixture: Fixture, scenario: String, literal: String) {
  switch scenario {
  case "normalized": fixture.searchValue = literal.precomposedStringWithCanonicalMapping
  case "extra": fixture.searchValue = literal + " "
  case "caret": fixture.selectedRange.location = literal.count
  case "field": fixture.textField = fixture.nested
  case "window": fixture.focusedWindow = fixture.nested
  case "systemFocus": fixture.systemFocus = fixture.nested
  case "missingValue":
    fixture.attributeOverride = { name, _ in
      if name == kAXValueAttribute { throw AXS.Failure(.noValue, operation: name) }
      return nil
    }
  default: break
  }
}

@Test(arguments: [
  "owned",
  "unknown",
  "wrongProfile",
  "ordinarySearch",
  "staleProfile",
  "selectionChanged",
  "sourceFocus",
  "duplicateSource",
  "reused",
  "extra",
  "closed",
  "duplicate",
  "sheet",
  "secure",
  "occupied",
  "readonly",
  "foreignWindow",
  "detached",
  "otherToolbar",
  "lateFocus",
  "lateWindow",
  "lateValue",
  "foreignPanel",
  "foreignToolbar",
  "foreignField",
  "lateOwner",
  "wrongProfileID",
  "lateProfileID",
  "profileLostDuringRead",
  "detachedDuringRead",
  "priorTransition",
  "lateTransition",
  "panelPID",
  "toolbarPID",
  "fieldPID",
  "lateFieldPID",
  "movedRange",
  "sameLength",
])
func `profile handoff requires one new window and independent address identity without writing`(
  _ scenario: String,
) throws {
  try withGeometryFixture { fixture, session, window in
    let test = ProfileHandoff(fixture, scenario: scenario)
    try test.check(session, window: window)
  }
}

private final class ProfileHandoff {
  let fixture: Fixture
  let scenario: String
  let old: AXS.Handle, field: AXS.Handle, address: AXS.Handle
  let other = AXS.Handle(), opened = AXS.Handle(), toolbar = AXS.Handle()
  var windows: [AXS.Handle]
  var checks = 0
  var valueReads = 0

  init(_ fixture: Fixture, scenario: String) {
    self.fixture = fixture
    self.scenario = scenario
    old = fixture.second
    field = fixture.first
    address = scenario == "ordinarySearch" ? AXS.Handle() : field
    windows = [old, other]
  }

  func check(_ session: AXS.Session, window: AXS.Element) throws {
    fixture.textField = fixture.nested
    fixture.systemFocus = fixture.nested
    fixture.sourceSelection = "fixture"
    fixture.attributeOverride = { [unowned self] in attribute($0, element: $1) }
    let focus = try #require(try session.textFocus(in: window, capturingSelection: true))
    if scenario == "selectionChanged" { fixture.sourceSelection = "different" }
    if scenario == "sameLength" { fixture.sourceSelection = "Fixture" }
    if scenario == "movedRange" { fixture.selectedRange.location += 1 }
    if scenario == "sourceFocus" { fixture.systemFocus = field }
    if scenario == "duplicateSource" { windows.append(old) }
    let profile = UUID()
    let pending = try session.pendingAddressTransition(from: focus, profile: profile)
    guard let pending else {
      #expect(["selectionChanged", "sameLength", "movedRange", "sourceFocus", "duplicateSource"].contains(scenario))
      return
    }

    windows = [opened, other, old]
    // Inject the provider's handles independently of window ordering and keyboard focus.
    fixture.hitOverride = { [opened, address] in $0 == .zero ? opened : address }
    let target = try session.element(at: .zero)
    let expectedField = try session.element(at: CGPoint(x: 1, y: 1))
    configureDestination()
    let matched = try session.matchesNewAddressField(after: pending, owns: { element in
      try owns(element, target: target, expectedField: expectedField, session: session)
    }, destination: {
      checks += 1
      if scenario == "unknown" || (checks == 2 && scenario == "staleProfile") { return nil }
      if checks == 2 { changeDestination() }
      let request = scenario == "priorTransition" || (checks == 2 && scenario == "lateTransition") ? UUID() : pending.id
      let lost = scenario == "profileLostDuringRead" && valueReads == 2
      let observed = scenario == "wrongProfileID" || (checks == 2 && scenario == "lateProfileID") || lost ?
        UUID() : profile
      return AXS.Session.AddressDestination(
        transition: request,
        profile: observed,
        window: ["wrongProfile", "reused"].contains(scenario) ? window : target,
        field: expectedField,
      )
    })
    #expect(matched == (scenario == "owned"))
    if ["detached", "otherToolbar"].contains(scenario) { #expect(valueReads == 0) }
    #expect(fixture.searchWrites.isEmpty && fixture.pressedHandles.isEmpty)
  }

  func attribute(_ name: String, element: AXS.Handle) -> AXS.ReadValue? {
    if name == kAXValueAttribute, element == field { valueReads += 1 }
    switch name {
    case kAXWindowsAttribute: return .elements(windows)
    case kAXRoleAttribute:
      return role(element)
    case kAXChildrenAttribute:
      return children(element)
    case kAXParentAttribute:
      if element == field || element == address { return .element(toolbar) }
      if element == toolbar { return .element(scenario == "otherToolbar" ? old : opened) }
    case kAXWindowAttribute where element == toolbar: return .element(opened)
    default: break
    }
    return nil
  }

  func children(_ element: AXS.Handle) -> AXS.ReadValue? {
    if element == old { return .elements([]) }
    if element == opened { return .elements(scenario == "sheet" ? [toolbar, other] : [toolbar]) }
    if element == toolbar, scenario == "detachedDuringRead", valueReads == 2 { return .elements([]) }
    if element == toolbar { return .elements(scenario == "detached" ? [] : address == field ? [field] : [
      field,
      address,
    ]) }
    return nil
  }

  func role(_ element: AXS.Handle) -> AXS.ReadValue? {
    if element == opened { return .string(kAXWindowRole) }
    if element == toolbar { return .string(kAXToolbarRole) }
    if element == other { return .string(kAXSheetRole) }
    return nil
  }

  func configureDestination() {
    fixture.focusedWindow = opened
    fixture.fieldWindow = scenario == "foreignWindow" ? old : opened
    fixture.textField = field
    fixture.systemFocus = field
    fixture.searchValue = scenario == "occupied" ? "existing" : ""
    fixture.secureField = scenario == "secure"
    fixture.settableAttributes[kAXSelectedTextAttribute] = scenario != "readonly"
    if scenario == "extra" { windows.append(AXS.Handle()) }
    if scenario == "closed" { windows.removeLast() }
    if scenario == "duplicate" { windows.append(opened) }
    if scenario == "reused" { windows = [old, other]; fixture.focusedWindow = old }
    if scenario == "panelPID" { fixture.owners[opened] = 43 }
    if scenario == "toolbarPID" { fixture.owners[toolbar] = 43 }
    if scenario == "fieldPID" { fixture.owners[field] = 43 }
  }

  func owns(
    _ element: AXS.Element, target: AXS.Element, expectedField: AXS.Element, session: AXS.Session,
  ) throws -> Bool {
    switch scenario {
    case "foreignPanel": element != target
    case "foreignToolbar": try session.read(.role, of: element).rawValue != kAXToolbarRole
    case "foreignField": element != expectedField
    case "lateOwner": checks < 2
    default: true
    }
  }

  func changeDestination() {
    if scenario == "lateFocus" { fixture.systemFocus = old }
    if scenario == "lateWindow" { windows.append(AXS.Handle()) }
    if scenario == "lateValue" { fixture.searchValue = "edited" }
    if scenario == "lateFieldPID" { fixture.owners[field] = 43 }
  }
}

@Test func `a new toolbar search field cannot prove address or profile ownership`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    fixture.sourceSelection = "private fixture"
    let before = try #require(try session.textFocus(in: window, capturingSelection: true))
    let destination = AXS.Handle(), toolbar = AXS.Handle(), field = fixture.first
    fixture.focusedWindow = destination
    fixture.fieldWindow = destination
    fixture.textField = field
    fixture.searchValue = ""
    fixture.settableAttributes[kAXSelectedTextAttribute] = true
    fixture.attributeOverride = { name, element in
      if name == kAXRoleAttribute, element == toolbar { return .string(kAXToolbarRole) }
      if name == kAXParentAttribute, element == field { return .element(toolbar) }
      if name == kAXParentAttribute, element == toolbar { return .element(destination) }
      return nil
    }
    let focused = try #require(try session.focusedElementInApplication())
    let parent = try #require(try session.parent(of: focused))
    #expect(try session.read(.role, of: parent).rawValue == kAXToolbarRole)
    #expect(try session.parent(of: parent) == session.focusedWindow())
    #expect(try session.read(.subrole, of: focused) == kAXSearchFieldSubrole)
    #expect(try session.read(.textValue, of: focused).isEmpty)
    #expect(try session.isSettable(.selectedText, of: focused))
    let result = try session.transferSelectionToSearch(after: before) { true }
    #expect(result == nil && fixture.searchWrites.isEmpty)
  }
}
