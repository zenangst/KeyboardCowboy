@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: [
  "success",
  "empty",
  "spaces",
  "newline",
  "tab",
  "secure",
  "changed",
  "same",
  "window",
  "newWindow",
  "occupied",
  "ordinary",
  "readonly",
  "lost",
  "uncaptured",
  "lateText",
  "lateField",
  "lateSecure",
  "lateLoss",
])
func `selection transfer writes once only in A new empty search field`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    let literal = "  $PASTEBOARD e\u{301}  "
    fixture.sourceSelection = ["empty": "", "spaces": "  ", "newline": "a\u{2028}b", "tab": "a\tb"][scenario] ?? literal
    fixture.secureField = scenario == "secure"
    if scenario == "changed" { fixture.nextSelection = "other" }
    let before = try session.textFocus(in: window, capturingSelection: scenario != "uncaptured")
    if ["empty", "spaces", "newline", "tab", "secure", "changed"].contains(scenario) {
      #expect(before == nil)
      return
    }
    let captured = try #require(before)
    if scenario != "same" { fixture.textField = fixture.first }
    if scenario == "window" { fixture.fieldWindow = fixture.nested }
    if scenario == "newWindow" {
      // An empty writable search field in a new window is not proof of a browser address field.
      fixture.focusedWindow = AXS.Handle()
      fixture.fieldWindow = fixture.focusedWindow
    }
    if scenario == "ordinary" { fixture.searchSubrole = "AXStandard" }
    fixture.searchValue = scenario == "occupied" ? "busy" : ""
    fixture.settableAttributes[kAXSelectedTextAttribute] = scenario != "readonly"
    var checks = 0
    let result = try session.transferSelectionToSearch(after: captured) {
      checks += 1
      if scenario == "lateText" { fixture.searchValue = "busy" }
      if scenario == "lateField" { fixture.textField = AXS.Handle() }
      if scenario == "lateSecure" { fixture.secureField = true }
      return scenario != "lost" && !(scenario == "lateLoss" && checks > 1)
    }
    #expect((result != nil) == (scenario == "success"))
    #expect(fixture.searchWrites.map { Array($0.utf8) } == (scenario == "success" ? [Array(literal.utf8)] : []))
  }
}

@Test(arguments: ["overflow", "lostFocus", "foreign", "secure", "movedWindow"])
func `selection capture rechecks ownership after range lookup before reading private text`(_ fault: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    fixture.sourceSelection = "a😀"
    var reads = 0
    fixture.attributeOverride = { [unowned fixture] name, _ in
      if name == kAXSelectedTextRangeAttribute {
        switch fault {
        case "overflow": fixture.selectedRange.location = Int.max - 1
        case "lostFocus": fixture.systemFocus = fixture.first
        case "foreign": fixture.owners[fixture.nested] = 99
        case "secure": fixture.secureField = true
        default: fixture.fieldWindow = fixture.first
        }
      }
      if name == kAXSelectedTextAttribute { reads += 1 }
      return nil
    }
    let capture = try session.textFocus(in: window, capturingSelection: true)
    #expect(capture == nil)
    #expect(reads == 0)
  }
}

@Test(arguments: ["foreign", "focus", "lateWindow", "lateSecure", "lateDisabled"])
func `search destination rejects unowned reads and changes during value lookup`(_ fault: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    let before = try #require(try session.textFocus(in: window))
    fixture.textField = fixture.first
    fixture.searchValue = ""
    fixture.settableAttributes[kAXSelectedTextAttribute] = true
    if fault == "foreign" { fixture.owners[fixture.first] = 43 }
    if fault == "focus" { fixture.systemFocus = fixture.nested }
    var reads = 0
    fixture.attributeOverride = { [unowned fixture] name, _ in
      if name == kAXValueAttribute {
        reads += 1
        if fault == "lateWindow" { fixture.fieldWindow = fixture.nested }
        if fault == "lateSecure" { fixture.secureField = true }
      }
      if name == kAXEnabledAttribute, fault == "lateDisabled", reads > 0 { return .bool(false) }
      return nil
    }
    #expect(try session.newEmptySearchField(after: before) == nil)
    #expect(reads == (fault == "foreign" || fault == "focus" ? 0 : 1))
    #expect(fixture.searchWrites.isEmpty)
  }
}

@Test(arguments: ["foreignWindow", "foreignField", "systemFocus", "moved", "invalidLength", "lateFocus", "lateOwner"])
func `selection provenance requires process focus and the original UTF16 range`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    fixture.sourceSelection = "a😀"
    let original = try #require(try session.textFocus(in: window, capturingSelection: true))
    switch scenario {
    case "foreignWindow": fixture.owners[fixture.second] = 77
    case "foreignField": fixture.owners[fixture.nested] = 77
    case "systemFocus": fixture.systemFocus = fixture.first
    case "moved": fixture.selectedRange.location += 1
    case "invalidLength": fixture.selectedRange.length = 2
    default:
      var reads = 0
      fixture.attributeOverride = { [unowned fixture] name, _ in
        if name == kAXSelectedTextAttribute {
          reads += 1
          if reads == 2 {
            if scenario == "lateFocus" {
              fixture.systemFocus = fixture.first
            } else { fixture.owners[fixture.nested] = 77 }
          }
        }
        return nil
      }
    }
    #expect(try !session.matchesSelectionSearch(after: original, menuSucceeded: false))
    #expect(fixture.searchWrites.isEmpty)
  }
}

@Test(arguments: ["missing", "pid", "undated", "relaunch", "duplicate", "windowChange", "fieldChange"])
func `search transition refuses an unstable destination baseline`(_ fault: String) throws {
  try withGeometryFixture { fixture, session, _ in
    let window = fixture.second
    var reads = 0, generations = 0
    fixture.textField = fixture.nested
    fixture.attributeOverride = { [unowned fixture] name, _ in
      guard name == kAXWindowsAttribute else { return nil }

      reads += 1
      if fault == "duplicate" { return .elements([window, window]) }
      if fault == "windowChange", reads == 2 { return .elements([]) }
      if fault == "fieldChange", reads == 2 { fixture.textField = fixture.first }
      return .elements([window])
    }
    let pending = try session.pendingSearchTransition(.openQuickly) {
      generations += 1
      if fault == "missing" { return nil }
      let time: TimeInterval = fault == "undated" ? .nan : fault == "relaunch" ? Double(generations) : 1
      return (fault == "pid" ? 43 : 42, Date(timeIntervalSince1970: time))
    }
    #expect(pending == nil)
    #expect(fixture.searchWrites.isEmpty && fixture.pressedHandles.isEmpty)
  }
}
