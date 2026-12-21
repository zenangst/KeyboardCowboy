@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: [
  "stable",
  "otherField",
  "otherWindow",
  "systemFocus",
  "foreignHit",
  "secure",
  "range",
  "scrolled",
  "role",
  "missingFocus",
  "lateFocus",
  "resized",
  "moved",
  "hitReplaced",
  "lateSystemFocus",
])
func `relative click pins the focused element and editor range across resolution`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let field = fixture.first, other = fixture.nested
    fixture.textField = field
    fixture.hitPoint = .zero
    var editor = true
    fixture.attributeOverride = { relativeRole($0, handle: $1, field: field, editor: editor) }
    let source = try #require(try session.pointerFocus(in: window))
    #expect(!source.matches(field, on: DispatchQueue(label: "other worker")))
    applyRelativeScenario(scenario, fixture: fixture, field: field, other: other, editor: &editor)
    let matches = try session.matchesPointerFocus(source, in: window, at: .zero) { _ in
      if scenario == "lateFocus" { fixture.focusedWindow = other }
      return scenario != "foreignHit"
    }
    #expect(matches == (scenario == "stable"))
  }
}

private func relativeRole(_ name: String, handle: AXS.Handle, field: AXS.Handle, editor: Bool) -> AXS.ReadValue? {
  name == kAXRoleAttribute && handle == field && editor ? .string(kAXTextAreaRole) : nil
}

private func applyRelativeScenario(
  _ scenario: String,
  fixture: Fixture,
  field: AXS.Handle,
  other: AXS.Handle,
  editor: inout Bool,
) {
  switch scenario {
  case "otherField": fixture.textField = other; fixture.systemFocus = other; fixture.hitHasWindow = true
  case "otherWindow": fixture.focusedWindow = other
  case "systemFocus": fixture.systemFocus = other
  case "secure": fixture.secureField = true
  case "role": editor = false
  case "missingFocus": fixture.textField = nil; fixture.hitHasWindow = true
  default: applyPointerChange(scenario, fixture: fixture, field: field, other: other)
  }
}

private func applyPointerChange(_ scenario: String, fixture: Fixture, field: AXS.Handle, other: AXS.Handle) {
  switch scenario {
  case "range": fixture.selectedRange.location += 1
  case "scrolled": fixture.rangeY += 20
  case "resized": fixture.frameSize.width += 40
  case "moved": fixture.framePosition.x += 10
  case "hitReplaced":
    var hits = 0
    fixture.hitOverride = { _ in
      hits += 1
      return hits == 1 ? field : other
    }
  case "lateSystemFocus":
    fixture.attributeOverride = { [unowned fixture] name, handle in
      if name == kAXSizeAttribute { fixture.systemFocus = other }
      return relativeRole(name, handle: handle, field: field, editor: true)
    }
  default: break
  }
}

@Test(arguments: [
  "stable",
  "existing",
  "unsupported",
  "duplicate",
  "foreignPlayer",
  "systemFocus",
  "appFocus",
  "document",
  "moved",
  "role",
  "description",
  "reparented",
  "sheet",
  "foreignHit",
  "lateHit",
  "outside",
  "reused",
  "foreignMenu",
  "otherWindow",
  "wrongParent",
  "missingLink",
  "twoMenus",
  "replaced",
  "unreadable",
  "cancelled",
  "finalHit",
  "emptyDocument",
  "foreignParent",
])
func `read only player evidence pins focus hits and both menu transitions`(_ scenario: String) throws {
  let request = AXS.Request()
  try withGeometryFixture(request: request) { fixture, session, _ in
    let evidence = PlayerEvidence(scenario, fixture: fixture, request: request)
    try evidence.check(fixture, session: session)
  }
}

private final class PlayerEvidence {
  let scenario: String
  let host: AXS.Handle, player: AXS.Handle, parent: AXS.Handle
  let request: AXS.Request
  let other = AXS.Handle(), first = AXS.Handle(), second = AXS.Handle()
  let point = CGPoint(x: -135, y: 45)
  var active: AXS.Handle?
  var hits = 0, links = 0
  var changed: Bool { active == second }

  init(_ scenario: String, fixture: Fixture, request: AXS.Request) {
    self.scenario = scenario
    self.request = request
    host = fixture.second
    player = fixture.first
    parent = fixture.nested
    active = scenario == "existing" ? first : nil
    if scenario == "foreignPlayer" { fixture.owners[player] = 43 }
    if scenario == "foreignParent" { fixture.owners[parent] = 43 }
    if scenario == "foreignMenu" { fixture.owners[second] = 43 }
    fixture.hitOverride = { [self] location in
      #expect(location == point)
      hits += 1
      if scenario == "finalHit", hits == 3 { return other }
      return scenario == "foreignHit" || (scenario == "lateHit" && hits == 2) ? other : player
    }
    fixture.attributeOverride = attribute
  }

  func attribute(_ name: String, node: AXS.Handle) throws -> AXS.ReadValue? {
    switch name {
    case kAXFocusedUIElementAttribute: return .element(changed && scenario == "appFocus" ? other : player)
    case kAXDocumentAttribute:
      if scenario == "emptyDocument" { return .string("") }
      return .string(changed && scenario == "document" ? "replacement" : "original")
    case kAXWindowAttribute: return .element(node == second && scenario == "otherWindow" ? other : host)
    case kAXRoleAttribute:
      return role(node)
    case kAXChildrenAttribute: return children(node)
    case kAXShownMenuUIElementAttribute: return try shownMenu(name)
    default: return try playerAttribute(name, node: node)
    }
  }

  func playerAttribute(_ name: String, node: AXS.Handle) throws -> AXS.ReadValue? {
    switch name {
    case kAXDescriptionAttribute:
      if node == player { return .string(changed && scenario == "description" ? "Different" : "Player") }
      if node == other, scenario == "duplicate" { return .string("Player") }
      throw AXS.Failure(.noValue, operation: name)
    case kAXParentAttribute:
      if node == player { return .element(changed && scenario == "reparented" ? other : parent) }
      return .element(node == second && scenario == "wrongParent" ? parent : player)
    default: return nil
    }
  }

  func role(_ node: AXS.Handle) -> AXS.ReadValue {
    if node == host { return .string(kAXWindowRole) }
    if node == first || node == second { return .string(kAXMenuRole) }
    if node == other, scenario == "sheet" { return .string(kAXSheetRole) }
    return .string(node == player && changed && scenario == "role" ? kAXButtonRole : kAXGroupRole)
  }

  func children(_ node: AXS.Handle) -> AXS.ReadValue {
    if node == host { return .elements(changed && scenario == "sheet" ? [parent, other] : [parent]) }
    if node == parent { return .elements(scenario == "duplicate" ? [player, other] : [player]) }
    if node == player,
       let active { return .elements(changed && scenario == "twoMenus" ? [first, second] : [active]) }
    return .elements([])
  }

  func shownMenu(_ name: String) throws -> AXS.ReadValue {
    if scenario == "unsupported" { throw AXS.Failure(.attributeUnsupported, operation: name) }
    guard let active, !(changed && scenario == "missingLink") else { throw AXS.Failure(.noValue, operation: name) }

    if changed {
      links += 1
      if scenario == "cancelled" { request.cancel() }
      if scenario == "unreadable" { throw AXS.Failure(.cannotComplete, operation: name) }
      if scenario == "replaced", links > 1 { return .element(first) }
    }
    return .element(active)
  }

  func check(_ fixture: Fixture, session: AXS.Session) throws {
    defer {
      #expect(fixture.pressedHandles.isEmpty && fixture.raisedHandles.isEmpty && fixture.frameWrites.isEmpty)
      #expect(fixture.selectedRowWrites.isEmpty && fixture.searchWrites.isEmpty)
    }
    let initial = try session.focusedPlayer(description: "Player")
    if ["existing", "unsupported", "duplicate", "foreignPlayer", "foreignParent", "emptyDocument"].contains(scenario) {
      #expect(initial == nil)
      return
    }
    let source = try #require(initial)
    let hit = try session.matchesPlayerHit(source, at: scenario == "outside" ? .zero : point)
    if ["foreignHit", "lateHit", "finalHit", "outside"].contains(scenario) {
      #expect(!hit)
      return
    }
    try #require(hit)
    active = first
    let opened = try #require(try session.newPlayerMenu(after: source))
    try #require(try session.matchesPlayerHit(opened, at: point))
    if scenario != "reused" { active = second }
    if scenario == "moved" { fixture.framePosition.x += 1 }
    if scenario == "systemFocus" { fixture.systemFocus = other }
    if scenario == "cancelled" {
      #expect(throws: CancellationError.self) { try session.newPlayerMenu(after: opened) }
      return
    }
    if scenario == "unreadable" {
      #expect(throws: AXS.Failure.self) { try session.newPlayerMenu(after: opened) }
      return
    }
    let next = try session.newPlayerMenu(after: opened)
    #expect((next != nil) == (scenario == "stable"))
    if scenario == "stable" {
      #expect(try !session.matchesPlayerHit(opened, at: point))
      #expect(try session.matchesPlayerHit(#require(next), at: point))
    }
  }
}

@Test(arguments: [
  "new",
  "reused",
  "otherOwner",
  "wrongWindow",
  "duplicate",
  "replaced",
  "both",
  "neither",
  "disabled",
  "swapped",
])
func `player menu needs a new reciprocal owner link and one unambiguous action`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let player = fixture.first, host = fixture.second, first = AXS.Handle(), second = AXS.Handle()
    let enter = AXS.Handle(), exit = AXS.Handle()
    var active = first, swapped = false
    fixture.textField = player
    fixture.attributeOverride = { name, element in
      switch name {
      case kAXWindowAttribute: return .element(scenario == "wrongWindow" && element == second ? first : host)
      case kAXShownMenuUIElementAttribute: return .element(active)
      case kAXRoleAttribute: return .string(element == enter || element == exit ? kAXMenuItemRole : kAXMenuRole)
      case kAXParentAttribute: return .element(scenario == "otherOwner" && element == second ? host : player)
      case kAXChildrenAttribute:
        if element ==
          player { return .elements(scenario == "duplicate" && active == second ? [first, second] : [active]) }
        return .elements(scenario == "both" ? [enter, exit] : scenario == "neither" ? [] : [swapped ? exit : enter])
      case kAXTitleAttribute: return .string(element == enter ? "Enter" : "Exit")
      case kAXEnabledAttribute: return .bool(scenario != "disabled")
      default: return nil
      }
    }
    let owner = try session.focusedElement()
    func menu() throws -> AXS.Element? { try session.ownedMenu(of: owner, in: window) { _ in true } }
    let initial = try #require(try menu())
    if scenario != "reused" { active = second }
    func transition() throws -> Bool {
      guard let next = try menu(), next != initial else { return false }

      let actions = try session.children(of: next)
        .filter { try ["Enter", "Exit"].contains(session.read(.title, of: $0)) }
      guard actions.count == 1, let item = actions.first, try session.read(.enabled, of: item) else { return false }

      if scenario == "replaced" { active = first }
      swapped = scenario == "swapped"
      return try menu() == next && session.children(of: next) == actions
    }
    #expect(try transition() == (scenario == "new"))
    #expect(fixture.pressedHandles.isEmpty)
  }
}

@Test(arguments: ["rename", "unrelated", "existing", "replacement"])
func `new sheet and matching button identifier do not identify a rename session`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let host = fixture.second, sheet = AXS.Handle(), button = AXS.Handle(), other = AXS.Handle()
    var shown = scenario == "existing", replaced = false
    fixture.advertisedActions = [kAXPressAction]
    fixture.attributeOverride = { name, element in
      switch name {
      case kAXChildrenAttribute:
        if element == host { return .elements(shown ? [sheet] : []) }
        return .elements([replaced ? other : button])
      case kAXRoleAttribute: return .string(element == sheet ? kAXSheetRole : kAXButtonRole)
      case kAXIdentifierAttribute: return .string("_NS:35")
      case kAXTitleAttribute: return .string(scenario == "unrelated" ? "Other" : "Rename")
      case kAXEnabledAttribute: return .bool(true)
      case kAXParentAttribute: return .element(sheet)
      default: return nil
      }
    }
    let empty = try session.attachedSheets(of: window).isEmpty
    shown = true
    let panel = try #require(try session.attachedSheets(of: window).first)
    let candidate = try #require(try session.children(of: panel).first)
    replaced = scenario == "replacement"
    let matches = try empty && session.parent(of: candidate) == panel && session
      .read(.identifier, of: candidate) == "_NS:35" &&
      session.read(.enabled, of: candidate) && session.actionNames(on: candidate).contains(kAXPressAction) &&
      session.children(of: panel) == [candidate]
    #expect(matches == (scenario == "rename" || scenario == "unrelated"))
    #expect(try session.read(.title, of: panel) == (scenario == "unrelated" ? "Other" : "Rename"))
    #expect(fixture.pressedHandles.isEmpty)
  }
}

@Test(arguments: ["stable", "insertMode", "otherDocument", "otherRevision"])
func `editor mode and document generation can change without changing AX selection`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.first
    fixture.selectedText = "sample"
    fixture.selectedRange = NSRange(location: 7, length: 6)
    fixture.hitPoint = .zero
    var mode = "normal", document = "fixture", contents = "before sample"
    fixture.attributeOverride = { name, _ in
      switch name {
      case kAXRoleAttribute: .string(kAXTextAreaRole)
      case kAXDocumentAttribute: .string(document)
      case kAXValueAttribute: .string(contents)
      default: nil
      }
    }
    let editor = try session.focusedElement()
    let original = try session.read(.document, of: window)
    let value = try session.read(.textValue, of: editor)
    let focus = try #require(try session.textFocus(in: window, capturingSelection: true))
    let pointer = try #require(try session.pointerFocus(in: window))
    if scenario == "insertMode" { mode = "insert" }
    if scenario == "otherDocument" { document = "another" }
    if scenario == "otherRevision" { contents = "edited sample" }
    #expect(try session.matchesSelectionSearch(after: focus, menuSucceeded: false))
    #expect(try session.matchesPointerFocus(pointer, in: window, at: .zero, owns: { _ in true }))
    // Only the fixture supplies editor mode. Even identical document bytes cannot prove it.
    let same = try session.read(.document, of: window) == original && session.read(.textValue, of: editor) == value
    #expect(same == (scenario == "stable" || scenario == "insertMode"))
    #expect((same && mode == "normal") == (scenario == "stable"))
    #expect(fixture.searchWrites.isEmpty)
  }
}
