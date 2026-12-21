@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: [
  "owned",
  "unsupported",
  "already",
  "existingChild",
  "otherLine",
  "otherEditor",
  "twoRows",
  "selection",
  "movedCaret",
  "reusedCoordinates",
  "noLink",
  "wrongParent",
  "wrongWindow",
  "foreignMenu",
  "twoMenus",
  "replacement",
  "sheet",
  "press",
  "duplicate",
  "otherRole",
  "otherText",
  "itemParent",
  "itemWindow",
  "disabled",
  "noPress",
  "foreignItem",
  "changedItem",
  "changedMenu",
  "staleRevision",
  "revoked",
])
func `editor row menu requires reciprocal identity from caret and gutter through opening`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let menu = RowMenu(scenario, fixture: fixture)
    try menu.check(fixture, session: session, window: window)
  }
}

private final class RowMenu {
  let scenario: String
  let editor: AXS.Handle, host: AXS.Handle
  let row = AXS.Handle(), other = AXS.Handle()
  let menu = AXS.Handle(), replacement = AXS.Handle(), gutter = CGPoint(x: -200, y: 45)
  let item = AXS.Handle(), second = AXS.Handle()
  var reads = 0
  var opened = false, links = 0
  init(_ scenario: String, fixture: Fixture) {
    self.scenario = scenario
    editor = fixture.first
    host = fixture.second
  }

  func check(_ fixture: Fixture, session: AXS.Session, window: AXS.Element) throws {
    fixture.advertisedActions = scenario == "noPress" ? [] : [kAXPressAction]
    fixture.textField = editor
    if scenario == "selection" { fixture.selectedRange.length = 1 }
    fixture.hitOverride = { [self] point in
      if scenario == "otherLine", point != gutter { return other }
      return opened && scenario == "reusedCoordinates" ? other : row
    }
    fixture.attributeOverride = readMenuAttribute
    let source = try session.pendingRowMenu(at: gutter, in: window, owns: { _ in true })
    guard let source else {
      #expect(["unsupported", "already", "existingChild", "otherLine", "otherEditor", "twoRows", "selection"]
        .contains(scenario))
      return
    }

    opened = true
    if scenario == "movedCaret" { fixture.selectedRange.location += 1 }
    let result = try session.shownRowMenu(after: source) { _ in scenario != "foreignMenu" || links == 0 }
    let invalid = [
      "movedCaret",
      "reusedCoordinates",
      "noLink",
      "wrongParent",
      "wrongWindow",
      "foreignMenu",
      "twoMenus",
      "replacement",
      "sheet",
    ]
    #expect((result == nil) == invalid.contains(scenario))
    #expect(fixture.pressedHandles.isEmpty)
    guard let result, scenario != "owned" else { return }

    let pressed = try session.pressRowMenuText("Example", in: result, after: source, owns: { candidate in
      if scenario == "foreignItem" { return try session.read(.role, of: candidate).rawValue != kAXStaticTextRole }
      return true
    }, isCurrent: {
      scenario != "revoked" && (scenario != "staleRevision" || reads < 2)
    })
    #expect(pressed == (scenario == "press"))
    #expect(fixture.pressedHandles == (pressed ? [item] : []))
  }

  func readMenuAttribute(_ name: String, _ element: AXS.Handle) throws -> AXS.ReadValue? {
    let active = (scenario == "replacement" && links > 1) || (scenario == "changedMenu" && reads > 0) ? replacement :
      menu
    let isItem = element == item || element == second
    switch name {
    case kAXEnabledAttribute: return .bool(scenario != "disabled")
    case kAXValueAttribute: return .string(scenario == "otherText" ? "Another" : "Example")
    case kAXRoleAttribute:
      return role(element, isItem: isItem)
    case kAXWindowAttribute, kAXParentAttribute, kAXSelectedRowsAttribute:
      return relation(name, element: element, isItem: isItem)
    case kAXChildrenAttribute:
      return children(element, active: active)
    case kAXShownMenuUIElementAttribute:
      return try shownMenu(name, active: active)
    default: return nil
    }
  }

  func role(_ element: AXS.Handle, isItem: Bool) -> AXS.ReadValue {
    if isItem { return .string(scenario == "otherRole" ? kAXButtonRole : kAXStaticTextRole) }
    if element == editor { return .string(kAXTextAreaRole) }
    if element == other, scenario == "sheet" { return .string(kAXSheetRole) }
    if element == row || element == other { return .string(kAXRowRole) }
    if element == host { return .string(kAXWindowRole) }
    return .string(kAXMenuRole)
  }

  func relation(_ name: String, element: AXS.Handle, isItem: Bool) -> AXS.ReadValue? {
    switch name {
    case kAXWindowAttribute:
      if isItem, scenario == "itemWindow" { return .element(other) }
      return .element(element == menu && scenario == "wrongWindow" ? other : host)
    case kAXParentAttribute:
      if isItem { return .element(scenario == "itemParent" ? row : menu) }
      if element == row || element == other { return .element(scenario == "otherEditor" ? host : editor) }
      return .element(scenario == "wrongParent" ? other : row)
    case kAXSelectedRowsAttribute:
      if scenario == "twoRows" { return .elements([row, other]) }
      return .elements([opened && scenario == "reusedCoordinates" ? other : row])
    default: return nil
    }
  }

  func children(_ element: AXS.Handle, active: AXS.Handle) -> AXS.ReadValue {
    if element == menu {
      reads += 1
      if scenario == "duplicate" { return .elements([item, second]) }
      return .elements([scenario == "changedItem" && reads > 1 ? second : item])
    }
    if element == host { return .elements(opened && scenario == "sheet" ? [other] : []) }
    if !opened { return .elements(scenario == "existingChild" ? [menu] : []) }
    return .elements(scenario == "twoMenus" ? [menu, replacement] : [active])
  }

  func shownMenu(_ name: String, active: AXS.Handle) throws -> AXS.ReadValue? {
    if scenario == "unsupported" { return nil }
    if scenario == "already" { return .element(menu) }
    guard opened, scenario != "noLink" else { throw AXS.Failure(.noValue, operation: name) }

    links += 1
    return .element(scenario == "replacement" && links > 1 ? replacement : active)
  }
}

@Test(arguments: [
  "success",
  "already",
  "wrongTab",
  "oldPane",
  "duplicate",
  "disabled",
  "foreign",
  "stale",
  "changed",
  "wrongParent",
  "wrongWindow",
  "menuItem",
  "noPress",
])
func `selected tab must own the new button`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let host = fixture.second, group = AXS.Handle(), tab = AXS.Handle(), other = AXS.Handle()
    let old = AXS.Handle(), pane = AXS.Handle(), button = AXS.Handle(), replacement = AXS.Handle()
    var switched = false
    var reads = 0
    fixture.advertisedActions = scenario == "noPress" ? [] : [kAXPressAction]
    func tabChildren(_ element: AXS.Handle) -> AXS.ReadValue {
      if element == host { return .elements([group]) }
      if element == pane {
        reads += 1
        if scenario == "duplicate" { return .elements([button, replacement]) }
        return .elements([scenario == "changed" && reads > 1 ? replacement : button])
      }
      return .elements([])
    }
    func readTabAttribute(_ name: String, _ element: AXS.Handle) -> AXS.ReadValue? {
      let selected = scenario == "already" || (switched && scenario != "wrongTab")
      switch name {
      case kAXRoleAttribute:
        return tabRole(element, host: host, group: group, pane: pane, scenario: scenario)
      case kAXChildrenAttribute: return tabChildren(element)
      case kAXTabsAttribute: return .elements([tab, other])
      case kAXSelectedAttribute: return .bool((element == tab) == selected)
      case kAXContentsAttribute: return .elements([switched && scenario != "oldPane" ? pane : old])
      case kAXTitleAttribute: return .string(element == tab ? "Panel" : element == other ? "Other" : "Filter")
      case kAXWindowAttribute: return .element(scenario == "wrongWindow" && element == button ? old : host)
      case kAXParentAttribute: return .element(
          (element == button || element == replacement) && scenario !=
            "wrongParent" ? pane : group,
        )
      case kAXEnabledAttribute: return .bool(element != button || scenario != "disabled")
      default: return nil
      }
    }
    fixture.attributeOverride = readTabAttribute
    guard let transition = try session.pendingTab("Panel", in: window, owns: { _ in true }) else {
      #expect(scenario == "already")
      return
    }

    switched = true
    let pressed = try session.pressTabButton(
      "Filter",
      after: transition,
      owns: { _ in scenario != "foreign" },
      isCurrent: { scenario != "stale" },
    )
    #expect(pressed == (scenario == "success"))
    #expect(fixture.pressedHandles == (pressed ? [button] : []))
  }
}

@Test func `attached sheets do not guess when missing ambiguous or unreadable`() throws {
  try withGeometryFixture { fixture, session, window in
    #expect(throws: AXS.Failure.self) { try session.attachedSheets(of: window) }
    fixture.sheets = []
    #expect(try session.attachedSheets(of: window).isEmpty)
    fixture.sheets = [fixture.first]
    let sheet = try #require(try session.attachedSheets(of: window).first)
    #expect(try session.parent(of: sheet) == window)
    fixture.sheets = [fixture.nested]
    #expect(try session.attachedSheets(of: window).first != sheet)
    fixture.sheets = [fixture.first, fixture.nested]
    #expect(try session.attachedSheets(of: window).count == 2)
    fixture.malformedRole = true
    #expect(throws: AXS.Failure.self) { try session.attachedSheets(of: window) }
  }
}

@Test(arguments: [
  "empty",
  "same",
  "secure",
  "occupied",
  "readonly",
  "ordinary",
  "otherWindow",
  "newWindow",
  "lastField",
  "lastWindow",
  "lastText",
  "lastSecure",
  "afterWrite",
  "newline",
])
func `search handoff requires changed empty writable search field`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    let before = try #require(try session.textFocus(in: window))
    if scenario != "same" { fixture.textField = fixture.first }
    fixture.secureField = scenario == "secure"
    if scenario == "ordinary" { fixture.searchSubrole = "AXStandard" }
    if scenario == "otherWindow" { fixture.fieldWindow = fixture.nested }
    fixture.searchValue = scenario == "occupied" ? "existing" : ""
    fixture.settableAttributes[kAXSelectedTextAttribute] = scenario != "readonly"
    if scenario == "newWindow" {
      fixture.focusedWindow = AXS.Handle()
      fixture.fieldWindow = fixture.focusedWindow
    }
    var checks = 0
    let result = try session.writeSearchText(scenario == "newline" ? "fixture\n" : "fixture", after: before) {
      checks += 1
      if checks == 2 {
        if scenario == "lastField" { fixture.textField = AXS.Handle() }
        if scenario == "lastWindow" { fixture.focusedWindow = AXS.Handle() }
        if scenario == "lastText" { fixture.searchValue = "busy" }
        if scenario == "lastSecure" { fixture.secureField = true }
      }
      return scenario != "afterWrite" || fixture.searchWrites.isEmpty
    }
    #expect((result != nil) == (scenario == "empty"))
    if let focus = result {
      #expect(try session.matchesSearchValue("fixture", focus: focus))
      #expect(try !session.matchesSearchValue("other", focus: focus))
      fixture.textField = fixture.nested
      #expect(try !session.matchesSearchValue("fixture", focus: focus))
    }
    #expect(fixture.searchWrites == (["empty", "afterWrite"].contains(scenario) ? ["fixture"] : []))
  }
}

private func tabRole(
  _ element: AXS.Handle, host: AXS.Handle, group: AXS.Handle, pane: AXS.Handle, scenario: String,
) -> AXS.ReadValue {
  if element == host { return .string(kAXWindowRole) }
  if element == group { return .string(kAXTabGroupRole) }
  if element == pane { return .string(kAXGroupRole) }
  return .string(scenario == "menuItem" ? kAXMenuItemRole : kAXButtonRole)
}
