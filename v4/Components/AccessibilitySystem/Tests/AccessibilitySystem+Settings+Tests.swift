@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: [
  "settings",
  "unrelated",
  "otherWindow",
  "foreign",
  "missing",
  "disabled",
  "wrongRole",
  "wrongSubrole",
  "noPress",
  "replaced",
  "lateSheet",
  "lostFocus",
])
func `close control ownership does not establish Settings identity`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let identity = try session.windowIdentity(window)
    var reads = 0
    fixture.advertisedActions = scenario == "noPress" ? [] : [kAXPressAction]
    fixture.attributeOverride = { [unowned fixture] name, element in
      readCloseFixture(name, element: element, fixture: fixture, scenario: scenario, reads: &reads)
    }
    let candidate = try session.verifiedCloseButton(for: identity) { _ in scenario != "foreign" }
    #expect((candidate != nil) == ["settings", "unrelated"].contains(scenario))
    #expect(fixture.pressedHandles.isEmpty)
  }
}

private func readCloseFixture(
  _ name: String,
  element: AXS.Handle,
  fixture: Fixture, scenario: String, reads: inout Int,
) -> AXS.ReadValue? {
  let host = fixture.second, button = fixture.first, other = fixture.nested
  switch name {
  case kAXFocusedWindowAttribute: return .element(scenario == "lostFocus" && reads > 0 ? other : host)
  case kAXChildrenAttribute: return .elements(scenario == "lateSheet" && reads > 0 ? [other] : [])
  case kAXRoleAttribute:
    return closeRole(element, host: host, other: other, scenario: scenario)
  case kAXCloseButtonAttribute:
    reads += 1
    if scenario == "missing" { return nil }
    return .element(scenario == "replaced" && reads > 1 ? other : button)
  case kAXSubroleAttribute:
    return .string(scenario == "wrongSubrole" ? kAXZoomButtonSubrole : kAXCloseButtonSubrole)
  case kAXWindowAttribute: return .element(scenario == "otherWindow" ? other : host)
  case kAXEnabledAttribute: return .bool(scenario != "disabled")
  default: return nil
  }
}

private func closeRole(_ element: AXS.Handle, host: AXS.Handle, other: AXS.Handle, scenario: String) -> AXS.ReadValue {
  if element == host { return .string(kAXWindowRole) }
  if element == other { return .string(kAXSheetRole) }
  return .string(scenario == "wrongRole" ? kAXMenuItemRole : kAXButtonRole)
}

@Test(arguments: [
  "success",
  "existing",
  "miss",
  "unrelated",
  "extra",
  "wrongPane",
  "duplicatePane",
  "disabledPane",
  "sameContents",
  "detachedPane",
  "notSelected",
  "otherParent",
  "duplicateChoice",
  "wrongChoice",
  "foreign",
  "stale",
  "noSelection",
  "unconfirmed",
  "twoSelected",
  "replacedButton",
  "replacedPane",
  "replacedClose",
  "sheet",
  "lostFocus",
  "lostOwner",
  "stillOpen",
  "lostOriginal",
  "wrongReturn",
  "foreignActive",
  "detachedActive",
  "changedActive",
], ["Day", "Night"])
func `settings transition pins the pane choice and close control through restoration`(
  _ scenario: String,
  label: String,
) throws {
  try withGeometryFixture { fixture, session, original in
    let settings = SettingsWindow(scenario, label: label, host: fixture.second)
    try settings.check(fixture, session: session, original: original)
  }
}

private final class SettingsWindow {
  let scenario: String, label: String, host: AXS.Handle
  let panel = AXS.Handle(), close = AXS.Handle(), selector = AXS.Handle()
  let old = AXS.Handle(), pane = AXS.Handle(), button = AXS.Handle(), other = AXS.Handle(), replacement = AXS.Handle()
  let sheet = AXS.Handle(), sibling = AXS.Handle()
  var opened = false
  var choiceReads = 0
  init(_ scenario: String, label: String, host: AXS.Handle) {
    self.scenario = scenario
    self.label = label
    self.host = host
  }

  func check(_ fixture: Fixture, session: AXS.Session, original: AXS.Element) throws {
    fixture.advertisedActions = [kAXPressAction]
    fixture.hitOverride = { [panel] _ in panel }
    let owner = try session.element(at: .zero)
    fixture.attributeOverride = { [unowned fixture, self] name, element in
      attribute(name, element: element, count: fixture.pressedHandles.count)
    }
    let result = try session.selectSettingsChoice((label, "Options"), open: {
      opened = true
      return scenario != "miss"
    }, settingsWindow: {
      if !opened { return scenario == "existing" ? owner : nil }
      if scenario == "unrelated" { return original }
      if scenario == "lostOwner", fixture.pressedHandles.count == 2 { return nil }
      return fixture.pressedHandles.count < 3 ? owner : nil
    }, owns: { [self] element in
      if scenario == "foreign" { return try session.read(.role, of: element).rawValue != kAXGroupRole }
      if scenario == "foreignActive", try session.read(.role, of: element) == .button {
        return try session.read(.accessibilityDescription, of: element) != "Other"
      }
      return true
    }, isCurrent: { scenario != "stale" || fixture.pressedHandles.isEmpty })
    checkResult(result, fixture: fixture)
  }

  func checkResult(_ result: Bool, fixture: Fixture) {
    let expected: [AXS.Handle] = switch scenario {
    case "success", "stillOpen", "lostOriginal", "wrongReturn": [selector, button, close]
    case "unconfirmed", "twoSelected", "replacedButton", "replacedPane", "replacedClose", "sheet", "lostFocus",
         "lostOwner": [
        selector,
        button,
      ]
    case "sameContents", "detachedPane", "notSelected", "otherParent", "duplicateChoice", "wrongChoice", "stale",
         "noSelection",
         "foreignActive", "detachedActive", "changedActive": [selector]
    default: []
    }
    #expect(result == (scenario == "success"))
    #expect(fixture.pressedHandles == expected)
    #expect(scenario != "existing" || !opened)
  }

  func attribute(_ name: String, element: AXS.Handle, count: Int) -> AXS.ReadValue? {
    let visible = opened && (count < 3 || scenario == "stillOpen")
    let active = count >= 2 && scenario == "replacedPane" ? replacement : pane
    switch name {
    case kAXWindowsAttribute:
      if visible { return .elements(scenario == "extra" ? [host, sibling, panel, other] : [host, sibling, panel]) }
      return .elements(count == 3 && scenario == "lostOriginal" ? [host] : [host, sibling])
    case kAXFocusedWindowAttribute:
      if count == 3, scenario == "wrongReturn" { return .element(sibling) }
      return .element(visible && !(count == 2 && scenario == "lostFocus") ? panel : host)
    case kAXCloseButtonAttribute: return .element(count == 2 && scenario == "replacedClose" ? replacement : close)
    default: return paneAttribute(name, element: element, count: count, active: active)
    }
  }

  func paneAttribute(_ name: String, element: AXS.Handle, count: Int, active: AXS.Handle) -> AXS.ReadValue? {
    switch name {
    case kAXRoleAttribute: return role(element, active: active)
    case kAXChildrenAttribute: return children(element, count: count, active: active)
    case kAXContentsAttribute: return .elements([count == 0 || scenario == "sameContents" ? old : active])
    case kAXParentAttribute:
      if element == button, scenario == "otherParent" { return .element(old) }
      if element == other, scenario == "detachedActive" { return .element(old) }
      return .element(element == selector || element == old || element == active ? panel : active)
    case kAXWindowAttribute: return .element(panel)
    default: return controlAttribute(name, element: element, count: count)
    }
  }

  func role(_ element: AXS.Handle, active: AXS.Handle) -> AXS.ReadValue {
    if element == panel || element == host { return .string(kAXWindowRole) }
    if element == selector { return .string(kAXStaticTextRole) }
    if element == old || element == active { return .string(kAXGroupRole) }
    if element == sheet { return .string(kAXSheetRole) }
    return .string(kAXButtonRole)
  }

  func children(_ element: AXS.Handle, count: Int, active: AXS.Handle) -> AXS.ReadValue {
    if element == panel {
      if count == 2, scenario == "sheet" { return .elements([selector, sheet]) }
      if scenario == "duplicatePane" { return .elements([selector, selector, old]) }
      if count > 0, scenario == "detachedPane" { return .elements([selector]) }
      return .elements([selector, count == 0 || scenario == "sameContents" ? old : active])
    }
    if element == active {
      choiceReads += 1
      return .elements([
        count == 2 && scenario == "replacedButton" ? replacement : button,
        scenario == "changedActive" && choiceReads > 1 ? replacement : other,
      ])
    }
    return .elements([])
  }

  func controlAttribute(_ name: String, element: AXS.Handle, count: Int) -> AXS.ReadValue? {
    switch name {
    case kAXSubroleAttribute: return .string(kAXCloseButtonSubrole)
    case kAXValueAttribute: return .string(scenario == "wrongPane" ? "Other" : "Options")
    case kAXDescriptionAttribute:
      return .string(
        scenario == "wrongChoice" || (element == other && scenario != "duplicateChoice") ||
          (element == replacement && scenario == "changedActive") ? "Other" : label,
      )
    case kAXSelectedAttribute:
      if element == selector { return .bool(count > 0 && scenario != "notSelected") }
      if element == other || (element == replacement && scenario == "changedActive") {
        return .bool((count < 2 && scenario != "noSelection") || scenario == "twoSelected")
      }
      return .bool(count == 2 && scenario != "unconfirmed")
    case kAXEnabledAttribute: return .bool(element != selector || scenario != "disabledPane")
    default: return nil
    }
  }
}
