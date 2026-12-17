@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

private typealias AX = AccessibilitySystem // swiftlint:disable:this type_name

/// A fresh fixture is constructed on the worker for every transaction.
private final class Fixture: AX.Transport {
  var frameWrites: [String] = []
  var failGeometry: String?
  var framePosition = CGPoint(x: -140, y: 40)
  var frameSize = CGSize(width: 30, height: 10)
  var geometryReadError = false
  var settableAttributes: [String: Bool] = [:]
  var selectedRowWrites: [AX.Handle] = []
  func selectRow(_ row: AX.Handle, in outline: AX.Handle) throws {
    #expect(outline == second)
    selectedRowWrites.append(row)
  }

  var settableError: AX.Failure?
  let app = AX.Handle()
  let otherApp = AX.Handle()
  let first = AX.Handle()
  let second = AX.Handle()
  let nested = AX.Handle()
  var timeoutHandles: Set<AX.Handle> = []
  var failWindows = false
  var failTimeout = false
  var failRaise = false
  var raisedHandles: [AX.Handle] = []
  var pressedHandles: [AX.Handle] = []
  var advertisedActions: [String] = []
  var mainHandle: AX.Handle?
  var selectedText = ""
  var sourceSelection: String? {
    didSet { selectedRange.length = sourceSelection?.utf16.count ?? 0 }
  }

  var nextSelection: String?
  var searchWrites: [String] = []
  var selectedRange = NSRange(location: 0, length: 0)
  var missingSelection = false
  var missingFirstURL = false
  var selectedFiles: [AX.Handle]?
  var stringURL = false
  var cycle = false
  var malformedRole = false
  var onRead: (() -> Void)?
  var attributeOverride: ((String, AX.Handle) throws -> AX.ReadValue?)?
  var batch: ((String, AX.Handle) throws -> (AX.ReadValue?, [AX.Handle]))?

  func readWithChildren(_ name: String, from handle: AX.Handle) throws -> (AX.ReadValue?, [AX.Handle])? {
    try batch?(name, handle)
  }

  var hitOverride: ((CGPoint) -> AX.Handle)?
  var hitPoint: CGPoint?
  var hitIsWindow = false
  var hitHasWindow = false
  var textField: AX.Handle?
  var sharedWindow = false
  var secureField = false
  var searchValue: String?
  var searchSubrole = kAXSearchFieldSubrole
  var fieldWindow: AX.Handle?
  var focusedWindow: AX.Handle?
  var selectBothDirectChildren = false
  var secondHasReadableChildren = false
  var sheets: [AX.Handle]?
  var nestedHasReadableChildren = false

  func application(_ pid: Int32) -> AX.Handle { pid == 43 ? otherApp : app }
  var owners: [AX.Handle: Int32] = [:]
  func processIdentifier(of handle: AX.Handle) throws -> Int32 { owners[handle] ?? (handle == otherApp ? 43 : 42) }
  var focusOnApp = false
  var systemFocus: AX.Handle?
  func focusedElement() throws -> AX.Handle { systemFocus ?? (focusOnApp ? app : textField ?? first) }
  func element(at point: CGPoint) throws -> AX.Handle {
    if let hitOverride { return hitOverride(point) }
    guard point == hitPoint else {
      throw AX.Failure(.noValue, operation: "elementAtPosition", rawAXStatus: AXError.noValue.rawValue)
    }

    return first
  }

  func setTimeout(_ seconds: Float, on handle: AX.Handle) throws {
    #expect(seconds > 0)
    if failTimeout {
      throw AX.Failure(
        .cannotComplete,
        operation: "setMessagingTimeout",
        rawAXStatus: -25204,
      )
    }
    timeoutHandles.insert(handle)
  }

  func read(_ name: String, from handle: AX.Handle) throws -> AX.ReadValue {
    onRead?()
    #expect(timeoutHandles.contains(handle))
    if let value = try attributeOverride?(name, handle) { return value }
    if name == "AXFocused" { return .bool(handle == second) }
    if name == "AXSelected" {
      return .bool(handle == first || handle == nested || (selectBothDirectChildren && handle == second))
    }
    let isApplication = handle == app || (sharedWindow && handle == otherApp)
    if name == "AXFocusedWindow", isApplication { return .element(focusedWindow ?? second) }
    if let textField {
      if name == kAXFocusedUIElementAttribute, isApplication { return .element(textField) }
      if handle == textField {
        if name == kAXWindowAttribute { return .element(fieldWindow ?? second) }
        if name == kAXRoleAttribute { return .string(kAXTextFieldRole) }
        if name == kAXEnabledAttribute { return .bool(true) }
        if name == kAXSubroleAttribute, secureField { return .string(kAXSecureTextFieldSubrole) }
        if let searchValue {
          if name == kAXSubroleAttribute { return .string(searchSubrole) }
          if name == kAXValueAttribute { return .string(searchValue) }
        }
      }
    }
    if name == kAXFocusedUIElementAttribute, handle == app, selectedFiles != nil { return .element(first) }
    if name == kAXSelectedRowsAttribute, handle == first, let selectedFiles { return .elements(selectedFiles) }
    if name == kAXURLAttribute, handle == nested, selectedFiles != nil { return .url(URL(fileURLWithPath: "/tmp/a file.png")) }
    if name == kAXWindowAttribute, handle == first, hitHasWindow { return .element(second) }
    if name == kAXMenuBarAttribute, handle == app { return .element(first) }
    if name == kAXEnabledAttribute { return .bool(handle == nested) }
    if name == "AXParent", handle == first { return .element(second) }
    if name == "AXPosition" {
      if geometryReadError { throw AX.Failure(.noValue, operation: name) }
      return .point(framePosition)
    }
    if name == kAXSelectedTextRangeAttribute { return .range(selectedRange) }
    if name == "AXSize" { return .size(frameSize) }
    if name == "AXSelectedText" {
      if handle == nested, let sourceSelection {
        if let nextSelection { self.sourceSelection = nextSelection }
        return .string(sourceSelection)
      }
      #expect(handle == first)
      if missingSelection { throw AX.Failure(.noValue, operation: name) }
      return .string(selectedText)
    }
    if name == "AXWindows" {
      if failWindows {
        throw AX.Failure(.cannotComplete, operation: name, rawAXStatus: -25204)
      }
      return .elements(handle == otherApp ? [nested] : [first, second])
    }

    if name == "AXChildren" {
      if handle == second, let sheets { return .elements(sheets) }
      if handle == app { return .elements([first, second]) }
      if handle == first { return .elements([nested]) }
      if handle == second, secondHasReadableChildren { return .elements([]) }
      if handle == nested, nestedHasReadableChildren { return .elements([]) }
      if cycle { return .elements([app]) }
      throw AX.Failure(.attributeUnsupported, operation: name)
    }

    if name == "AXRole" {
      if malformedRole { return .malformed }
      if sheets?.contains(handle) == true { return .string(kAXSheetRole) }
      if handle == first, hitIsWindow { return .string(kAXWindowRole) }
      return .string(handle == app ? "AXApplication" : "AXWebArea")
    }

    if name == "AXURL" {
      if handle == first, missingFirstURL { throw AX.Failure(.noValue, operation: name) }
      if stringURL { return .string("https://example.com") }
      let path = handle == first ? "first" : handle == second ? "second" : "nested"
      return .url(URL(string: "https://example.com/\(path)")!)
    }

    throw AX.Failure(.attributeUnsupported, operation: name)
  }

  func isSettable(_ name: String, on handle: AX.Handle) throws -> Bool {
    #expect(timeoutHandles.contains(handle))
    if name == kAXSelectedTextAttribute, handle == textField { return settableAttributes[name] == true }
    #expect(handle == second)
    if let settableError { throw settableError }
    guard let settable = settableAttributes[name] else {
      throw AX.Failure(.attributeUnsupported, operation: name)
    }

    return settable
  }

  var rangeY = 40
  func bounds(for range: NSRange, from handle: AX.Handle) throws -> CGRect {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == first)
    #expect(range == selectedRange)
    return CGRect(x: -140, y: rangeY, width: range.length * 8, height: 10)
  }

  func actionNames(on handle: AX.Handle) throws -> [String] {
    #expect(timeoutHandles.contains(handle))
    return advertisedActions
  }

  func perform(_ action: AX.Action, on handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    switch action {
    case .raise:
      if failRaise {
        throw AX.Failure(.actionUnsupported, operation: kAXRaiseAction,
                         rawAXStatus: AXError.actionUnsupported.rawValue)
      }
      raisedHandles.append(handle)
    case .press:
      pressedHandles.append(handle)
    case .pick:
      #expect(handle == nested)
    case let .advertised(name):
      #expect(advertisedActions.contains(name))
    }
  }

  func write(_ name: String, value: Bool, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == "AXMain")
    mainHandle = value ? handle : nil
  }

  func write(_ name: String, value: String, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(handle == first)
    #expect(name == "AXSelectedText")
    selectedText = value
    if searchValue != nil {
      searchWrites.append(value)
      searchValue = value
    }
  }

  func write(_ name: String, value: CGPoint, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == kAXPositionAttribute)
    frameWrites.append(name)
    if failGeometry == name { throw AX.Failure(.cannotComplete, operation: name, rawAXStatus: -25204) }
    framePosition = value
  }

  func write(_ name: String, value: CGSize, to handle: AX.Handle) throws {
    #expect(timeoutHandles.contains(handle))
    #expect(name == kAXSizeAttribute)
    frameWrites.append(name)
    if failGeometry == name { throw AX.Failure(.cannotComplete, operation: name, rawAXStatus: -25204) }
    frameSize = CGSize(width: max(100, value.width), height: value.height)
  }
}

@Test func `reads and performs an advertised action within the session`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.advertisedActions = ["AXPress", "Name:Close\nTarget:0x0\nSelector:(null)"]
    let actions = try session.actionNames(on: window)
    #expect(actions == fixture.advertisedActions)
    try session.perform(.advertised(#require(actions.last)), on: window)
  }
}

@Test func `queries position and size settable without writing`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.settableAttributes = [kAXPositionAttribute: true, kAXSizeAttribute: false]
    let positionSettable = try session.isSettable(.position, of: window)
    let sizeSettable = try session.isSettable(.size, of: window)
    #expect(positionSettable)
    #expect(!sizeSettable)
    #expect(fixture.frameWrites.isEmpty)
  }
}

@Test(arguments: [AX.Failure.Kind.attributeUnsupported, .cannotComplete])
private func `settable query preserves transport failure`(kind: AX.Failure.Kind) throws {
  try withGeometryFixture { fixture, session, window in
    let status: AXError = kind == .attributeUnsupported ? .attributeUnsupported : .cannotComplete
    fixture.settableError = AX.Failure(kind, operation: kAXPositionAttribute, rawAXStatus: status.rawValue)
    let failure = #expect(throws: AX.Failure.self) {
      try session.isSettable(.position, of: window)
    }
    #expect(failure?.kind == kind)
    #expect(failure?.operation == kAXPositionAttribute)
    #expect(failure?.rawAXStatus == status.rawValue)
  }
}

@Test func `frame write reports observed clamping and orders position before size`() throws {
  try withGeometryFixture { fixture, session, window in
    let requested = CGRect(x: -400, y: -20, width: 65, height: 200)
    let observed = try session.setFrame(requested, of: window)
    #expect(observed == CGRect(x: -400, y: -20, width: 100, height: 200))
    #expect(fixture.frameWrites == [kAXPositionAttribute, kAXSizeAttribute])
  }
}

@Test(arguments: [AX.FrameWriteFailure.Step.position, .size, .readback])
private func `frame write reports failed step without rollback`(step: AX.FrameWriteFailure.Step) throws {
  try withGeometryFixture { fixture, session, window in
    fixture.failGeometry = step == .position ? kAXPositionAttribute : step == .size ? kAXSizeAttribute : nil
    fixture.geometryReadError = step == .readback
    let requested = CGRect(x: 20, y: 40, width: 300, height: 200)
    do {
      _ = try session.setFrame(requested, of: window)
      Issue.record("Expected frame write failure")
    } catch let failure as AX.FrameWriteFailure {
      #expect(failure.step == step)
      let cause = try #require(failure.cause as? AX.Failure)
      #expect(cause.kind == (step == .readback ? .noValue : .cannotComplete))
      #expect(cause.rawAXStatus == (step == .readback ? nil : -25204))
    }
    #expect(fixture.frameWrites == (step == .position ? [kAXPositionAttribute] : [kAXPositionAttribute, kAXSizeAttribute]))
    #expect(fixture.framePosition.x == (step == .position ? -140 : 20))
    #expect(fixture.frameSize.width == (step == .readback ? 300 : 30))
  }
}

@Test func `invalid geometry does not write any attribute`() throws {
  try withGeometryFixture { fixture, session, window in
    #expect(throws: AX.Failure.self) {
      try session.setFrame(CGRect(x: 20, y: 40, width: -1, height: 200), of: window)
    }
    #expect(throws: AX.Failure.self) {
      try session.write(.position, value: CGPoint(x: CGFloat.infinity, y: 0), to: window)
    }
    #expect(fixture.frameWrites.isEmpty)
  }
}

@Test(arguments: ["selected", "ignored", "unsupported", "foreign", "replaced", "cancelled", "multiple", "already", "focusLost", "offscreen", "scrolled", "reordered"])
func `sidebar selection requires one verified row and checks the result`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, outline in
    let root = fixture.second, row = fixture.first, cell = fixture.nested, label = AX.Handle()
    let other = AX.Handle()
    let offscreen = ["offscreen", "scrolled", "reordered"].contains(scenario)
    var verified = false
    fixture.settableAttributes[kAXSelectedRowsAttribute] = scenario != "unsupported"
    if scenario == "foreign" { fixture.owners[row] = 43 }
    fixture.attributeOverride = { [weak fixture] name, node in
      let wrote = fixture?.selectedRowWrites.isEmpty == false
      switch name {
      case kAXRoleAttribute:
        return .string(node == root ? kAXOutlineRole : node == row ? kAXRowRole : node == cell ? kAXCellRole : kAXStaticTextRole)
      case kAXChildrenAttribute: return .elements([label])
      case kAXParentAttribute: return .element(node == label ? cell : node == cell ? row : root)
      case kAXRowsAttribute:
        if scenario == "reordered", verified { return .elements([other, row]) }
        return .elements(scenario == "replaced" ? [] : [row, other])
      case kAXVisibleRowsAttribute: return .elements(scenario == "scrolled" && verified ? [row] : [other])
      case kAXSelectedRowsAttribute:
        if scenario == "multiple" { return .elements([row, cell]) }
        return .elements(scenario == "already" || (wrote && scenario != "ignored") ? [row] : [])
      case kAXEnabledAttribute: return .bool(true)
      default: return nil
      }
    }
    let target = try #require(session.children(of: outline).first)
    if offscreen {
      #expect(try session.sidebarRow(at: 0, in: outline) != nil)
      #expect(try session.sidebarRow(at: 2, in: outline) == nil)
    }
    func select() throws -> Bool? {
      try session.selectSidebarRow(containing: target, in: outline, requireOffscreen: offscreen, expectedRowIndex: offscreen ? 0 : nil, verify: {
        verified = true
        if scenario == "cancelled" { throw CancellationError() }
      }, canSubmit: { scenario != "focusLost" })
    }
    switch scenario {
    case "selected", "offscreen": #expect(try select() == true)
    case "already": #expect(try select() == false)
    case "unsupported": #expect(try select() == nil)
    case "cancelled": #expect(throws: CancellationError.self) { try select() }
    default: #expect(throws: AX.Failure.self) { try select() }
    }
    #expect(fixture.selectedRowWrites == (["selected", "ignored", "offscreen"].contains(scenario) ? [row] : []))
  }
}

private func withGeometryFixture(_ test: (Fixture, AX.Session, AX.Element) throws -> Void) throws {
  let queue = DispatchQueue(label: "GeometryFixture")
  try queue.sync {
    let fixture = Fixture()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { session.invalidate() }
    let window = try #require(try session.focusedWindow())
    try test(fixture, session, window)
  }
}

@Test(arguments: ["stable", "otherField", "otherWindow", "systemFocus", "foreignHit", "secure", "range", "scrolled", "role", "missingFocus", "lateFocus",
                  "resized", "moved", "hitReplaced", "lateSystemFocus"])
func `relative click pins the focused element and editor range across resolution`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let field = fixture.first, other = fixture.nested
    fixture.textField = field
    fixture.hitPoint = .zero
    var editor = true
    fixture.attributeOverride = { name, handle in
      if name == kAXRoleAttribute, handle == field, editor { return .string(kAXTextAreaRole) }
      return nil
    }
    let source = try #require(try session.pointerFocus(in: window))
    #expect(!source.matches(field, on: DispatchQueue(label: "other worker")))
    switch scenario {
    case "otherField": fixture.textField = other; fixture.systemFocus = other; fixture.hitHasWindow = true
    case "otherWindow": fixture.focusedWindow = other
    case "systemFocus": fixture.systemFocus = other
    case "secure": fixture.secureField = true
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
        return name == kAXRoleAttribute && handle == field ? .string(kAXTextAreaRole) : nil
      }
    case "role": editor = false
    case "missingFocus": fixture.textField = nil; fixture.hitHasWindow = true
    default: break
    }
    let matches = try session.matchesPointerFocus(source, in: window, at: .zero) { _ in
      if scenario == "lateFocus" { fixture.focusedWindow = other }
      return scenario != "foreignHit"
    }
    #expect(matches == (scenario == "stable"))
  }
}

@Test(arguments: ["new", "reused", "otherOwner", "wrongWindow", "duplicate", "replaced", "both", "neither", "disabled", "swapped"])
func `player menu needs a new reciprocal owner link and one unambiguous action`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let player = fixture.first, host = fixture.second, first = AX.Handle(), second = AX.Handle()
    let enter = AX.Handle(), exit = AX.Handle()
    var active = first, swapped = false
    fixture.textField = player
    fixture.attributeOverride = { name, element in
      switch name {
      case kAXWindowAttribute: return .element(scenario == "wrongWindow" && element == second ? first : host)
      case kAXShownMenuUIElementAttribute: return .element(active)
      case kAXRoleAttribute: return .string(element == enter || element == exit ? kAXMenuItemRole : kAXMenuRole)
      case kAXParentAttribute: return .element(scenario == "otherOwner" && element == second ? host : player)
      case kAXChildrenAttribute:
        if element == player { return .elements(scenario == "duplicate" && active == second ? [first, second] : [active]) }
        return .elements(scenario == "both" ? [enter, exit] : scenario == "neither" ? [] : [swapped ? exit : enter])
      case kAXTitleAttribute: return .string(element == enter ? "Enter" : "Exit")
      case kAXEnabledAttribute: return .bool(scenario != "disabled")
      default: return nil
      }
    }
    let owner = try session.focusedElement()
    func menu() throws -> AX.Element? { try session.ownedMenu(of: owner, in: window) { _ in true } }
    let initial = try #require(try menu())
    if scenario != "reused" { active = second }
    func transition() throws -> Bool {
      guard let next = try menu(), next != initial else { return false }

      let actions = try session.children(of: next).filter { try ["Enter", "Exit"].contains(session.read(.title, of: $0)) }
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
    let host = fixture.second, sheet = AX.Handle(), button = AX.Handle(), other = AX.Handle()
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
    let matches = try empty && session.parent(of: candidate) == panel && session.read(.identifier, of: candidate) == "_NS:35" &&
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

@Test(arguments: ["owned", "unsupported", "already", "existingChild", "otherLine", "otherEditor", "twoRows", "selection",
                  "movedCaret", "reusedCoordinates", "noLink", "wrongParent", "wrongWindow", "foreignMenu", "twoMenus", "replacement", "sheet",
                  "press", "duplicate", "otherRole", "otherText", "itemParent", "itemWindow", "disabled", "noPress", "foreignItem",
                  "changedItem", "changedMenu", "staleRevision", "revoked"])
func `editor row menu requires reciprocal identity from caret and gutter through opening`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let editor = fixture.first, host = fixture.second, row = AX.Handle(), other = AX.Handle()
    let menu = AX.Handle(), replacement = AX.Handle(), gutter = CGPoint(x: -200, y: 45)
    let item = AX.Handle(), second = AX.Handle()
    var reads = 0
    fixture.advertisedActions = scenario == "noPress" ? [] : [kAXPressAction]
    fixture.textField = editor
    if scenario == "selection" { fixture.selectedRange.length = 1 }
    var opened = false, links = 0
    fixture.hitOverride = { point in
      if scenario == "otherLine", point != gutter { return other }
      return opened && scenario == "reusedCoordinates" ? other : row
    }
    fixture.attributeOverride = { name, element in
      let active = (scenario == "replacement" && links > 1) || (scenario == "changedMenu" && reads > 0) ? replacement : menu
      let isItem = element == item || element == second
      switch name {
      case kAXEnabledAttribute: return .bool(scenario != "disabled")
      case kAXValueAttribute: return .string(scenario == "otherText" ? "Another" : "Example")
      case kAXRoleAttribute:
        if isItem { return .string(scenario == "otherRole" ? kAXButtonRole : kAXStaticTextRole) }
        if element == editor { return .string(kAXTextAreaRole) }
        if element == other, scenario == "sheet" { return .string(kAXSheetRole) }
        if element == row || element == other { return .string(kAXRowRole) }
        if element == host { return .string(kAXWindowRole) }
        return .string(kAXMenuRole)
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
      case kAXChildrenAttribute:
        if element == menu {
          reads += 1
          if scenario == "duplicate" { return .elements([item, second]) }
          return .elements([scenario == "changedItem" && reads > 1 ? second : item])
        }
        if element == host { return .elements(opened && scenario == "sheet" ? [other] : []) }
        if !opened { return .elements(scenario == "existingChild" ? [menu] : []) }
        return .elements(scenario == "twoMenus" ? [menu, replacement] : [active])
      case kAXShownMenuUIElementAttribute:
        if scenario == "unsupported" { return nil }
        if scenario == "already" { return .element(menu) }
        guard opened, scenario != "noLink" else { throw AX.Failure(.noValue, operation: name) }

        links += 1
        return .element(scenario == "replacement" && links > 1 ? replacement : active)
      default: return nil
      }
    }
    let source = try session.pendingRowMenu(at: gutter, in: window, owns: { _ in true })
    guard let source else {
      #expect(["unsupported", "already", "existingChild", "otherLine", "otherEditor", "twoRows", "selection"].contains(scenario))
      return
    }

    opened = true
    if scenario == "movedCaret" { fixture.selectedRange.location += 1 }
    let result = try session.shownRowMenu(after: source) { _ in scenario != "foreignMenu" || links == 0 }
    let invalid = ["movedCaret", "reusedCoordinates", "noLink", "wrongParent", "wrongWindow", "foreignMenu", "twoMenus", "replacement", "sheet"]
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
}

@Test(arguments: ["success", "already", "wrongTab", "oldPane", "duplicate", "disabled", "foreign", "stale", "changed", "wrongParent", "wrongWindow", "menuItem", "noPress"])
func `selected tab must own the new button`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let host = fixture.second, group = AX.Handle(), tab = AX.Handle(), other = AX.Handle()
    let old = AX.Handle(), pane = AX.Handle(), button = AX.Handle(), replacement = AX.Handle()
    var switched = false
    var reads = 0
    fixture.advertisedActions = scenario == "noPress" ? [] : [kAXPressAction]
    fixture.attributeOverride = { name, element in
      let selected = scenario == "already" || (switched && scenario != "wrongTab")
      switch name {
      case kAXRoleAttribute:
        if element == host { return .string(kAXWindowRole) }
        if element == group { return .string(kAXTabGroupRole) }
        if element == pane { return .string(kAXGroupRole) }
        return .string(scenario == "menuItem" ? kAXMenuItemRole : kAXButtonRole)
      case kAXChildrenAttribute:
        if element == host { return .elements([group]) }
        if element == pane {
          reads += 1
          if scenario == "duplicate" { return .elements([button, replacement]) }
          return .elements([scenario == "changed" && reads > 1 ? replacement : button])
        }
        return .elements([])
      case kAXTabsAttribute: return .elements([tab, other])
      case kAXSelectedAttribute: return .bool((element == tab) == selected)
      case kAXContentsAttribute: return .elements([switched && scenario != "oldPane" ? pane : old])
      case kAXTitleAttribute: return .string(element == tab ? "Panel" : element == other ? "Other" : "Filter")
      case kAXWindowAttribute: return .element(scenario == "wrongWindow" && element == button ? old : host)
      case kAXParentAttribute: return .element((element == button || element == replacement) && scenario != "wrongParent" ? pane : group)
      case kAXEnabledAttribute: return .bool(element != button || scenario != "disabled")
      default: return nil
      }
    }
    guard let transition = try session.pendingTab("Panel", in: window, owns: { _ in true }) else {
      #expect(scenario == "already")
      return
    }

    switched = true
    let pressed = try session.pressTabButton("Filter", after: transition, owns: { _ in scenario != "foreign" }, isCurrent: { scenario != "stale" })
    #expect(pressed == (scenario == "success"))
    #expect(fixture.pressedHandles == (pressed ? [button] : []))
  }
}

@Test func `attached sheets do not guess when missing ambiguous or unreadable`() throws {
  try withGeometryFixture { fixture, session, window in
    #expect(throws: AX.Failure.self) { try session.attachedSheets(of: window) }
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
    #expect(throws: AX.Failure.self) { try session.attachedSheets(of: window) }
  }
}

@Test(arguments: ["empty", "same", "secure", "occupied", "readonly", "ordinary", "otherWindow", "newWindow", "lastField", "lastWindow", "lastText", "lastSecure", "afterWrite", "newline"])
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
      fixture.focusedWindow = AX.Handle()
      fixture.fieldWindow = fixture.focusedWindow
    }
    var checks = 0
    let result = try session.writeSearchText(scenario == "newline" ? "fixture\n" : "fixture", after: before) {
      checks += 1
      if checks == 2 {
        if scenario == "lastField" { fixture.textField = AX.Handle() }
        if scenario == "lastWindow" { fixture.focusedWindow = AX.Handle() }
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

@Test(arguments: ["owned", "noGrant", "wrongSession", "occupied", "selection", "secure", "readonly", "partial",
                  "normalized", "extra", "caret", "field", "window", "systemFocus", "revoked", "reusedField", "lateEdit", "missingValue"],
      [false, true])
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
      switch scenario {
      case "normalized": fixture.searchValue = literal.precomposedStringWithCanonicalMapping
      case "extra": fixture.searchValue = literal + " "
      case "caret": fixture.selectedRange.location = literal.count
      case "field": fixture.textField = fixture.nested
      case "window": fixture.focusedWindow = fixture.nested
      case "systemFocus": fixture.systemFocus = fixture.nested
      case "missingValue":
        fixture.attributeOverride = { name, _ in
          if name == kAXValueAttribute { throw AX.Failure(.noValue, operation: name) }
          return nil
        }
      default: break
      }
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

@Test(arguments: ["owned", "unknown", "wrongProfile", "ordinarySearch", "staleProfile", "selectionChanged", "sourceFocus",
                  "duplicateSource", "reused", "extra", "closed", "duplicate", "sheet", "secure", "occupied", "readonly",
                  "foreignWindow", "detached", "otherToolbar", "lateFocus", "lateWindow", "lateValue",
                  "foreignPanel", "foreignToolbar", "foreignField", "lateOwner", "wrongProfileID", "lateProfileID",
                  "priorTransition", "lateTransition", "panelPID", "toolbarPID", "fieldPID", "lateFieldPID", "movedRange", "sameLength"])
func `profile handoff requires one new window and independent address identity without writing`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let old = fixture.second, other = AX.Handle(), opened = AX.Handle(), toolbar = AX.Handle(), field = fixture.first
    let address = scenario == "ordinarySearch" ? AX.Handle() : field
    var windows = [old, other]
    var checks = 0
    fixture.textField = fixture.nested
    fixture.systemFocus = fixture.nested
    fixture.sourceSelection = "fixture"
    fixture.attributeOverride = { name, element in
      switch name {
      case kAXWindowsAttribute: return .elements(windows)
      case kAXRoleAttribute:
        if element == opened { return .string(kAXWindowRole) }
        if element == toolbar { return .string(kAXToolbarRole) }
        if element == other { return .string(kAXSheetRole) }
      case kAXChildrenAttribute:
        if element == old { return .elements([]) }
        if element == opened { return .elements(scenario == "sheet" ? [toolbar, other] : [toolbar]) }
        if element == toolbar { return .elements(scenario == "detached" ? [] : address == field ? [field] : [field, address]) }
      case kAXParentAttribute:
        if element == field || element == address { return .element(toolbar) }
        if element == toolbar { return .element(scenario == "otherToolbar" ? old : opened) }
      case kAXWindowAttribute where element == toolbar: return .element(opened)
      default: break
      }
      return nil
    }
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
    fixture.hitOverride = { $0 == .zero ? opened : address }
    let target = try session.element(at: .zero)
    let expectedField = try session.element(at: CGPoint(x: 1, y: 1))
    fixture.focusedWindow = opened
    fixture.fieldWindow = scenario == "foreignWindow" ? old : opened
    fixture.textField = field
    fixture.systemFocus = field
    fixture.searchValue = scenario == "occupied" ? "existing" : ""
    fixture.secureField = scenario == "secure"
    fixture.settableAttributes[kAXSelectedTextAttribute] = scenario != "readonly"
    if scenario == "extra" { windows.append(AX.Handle()) }
    if scenario == "closed" { windows.removeLast() }
    if scenario == "duplicate" { windows.append(opened) }
    if scenario == "reused" { windows = [old, other]; fixture.focusedWindow = old }
    if scenario == "panelPID" { fixture.owners[opened] = 43 }
    if scenario == "toolbarPID" { fixture.owners[toolbar] = 43 }
    if scenario == "fieldPID" { fixture.owners[field] = 43 }
    let matched = try session.matchesNewAddressField(after: pending, owns: { element in
      switch scenario {
      case "foreignPanel": element != target
      case "foreignToolbar": try session.read(.role, of: element).rawValue != kAXToolbarRole
      case "foreignField": element != expectedField
      case "lateOwner": checks < 2
      default: true
      }
    }) {
      checks += 1
      if scenario == "unknown" || (checks == 2 && scenario == "staleProfile") { return nil }
      if checks == 2 {
        if scenario == "lateFocus" { fixture.systemFocus = old }
        if scenario == "lateWindow" { windows.append(AX.Handle()) }
        if scenario == "lateValue" { fixture.searchValue = "edited" }
        if scenario == "lateFieldPID" { fixture.owners[field] = 43 }
      }
      let request = scenario == "priorTransition" || (checks == 2 && scenario == "lateTransition") ? UUID() : pending.id
      let observed = scenario == "wrongProfileID" || (checks == 2 && scenario == "lateProfileID") ? UUID() : profile
      return (request, observed, ["wrongProfile", "reused"].contains(scenario) ? window : target, expectedField)
    }
    #expect(matched == (scenario == "owned"))
    #expect(fixture.searchWrites.isEmpty && fixture.pressedHandles.isEmpty)
  }
}

@Test func `a new toolbar search field cannot prove address or profile ownership`() throws {
  try withGeometryFixture { fixture, session, window in
    fixture.textField = fixture.nested
    fixture.sourceSelection = "private fixture"
    let before = try #require(try session.textFocus(in: window, capturingSelection: true))
    let destination = AX.Handle(), toolbar = AX.Handle(), field = fixture.first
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

@Test(arguments: ["success", "empty", "spaces", "newline", "tab", "secure", "changed", "same", "window", "newWindow", "occupied", "ordinary", "readonly", "lost", "uncaptured", "lateText", "lateField", "lateSecure", "lateLoss"])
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
      fixture.focusedWindow = AX.Handle()
      fixture.fieldWindow = fixture.focusedWindow
    }
    if scenario == "ordinary" { fixture.searchSubrole = "AXStandard" }
    fixture.searchValue = scenario == "occupied" ? "busy" : ""
    fixture.settableAttributes[kAXSelectedTextAttribute] = scenario != "readonly"
    var checks = 0
    let result = try session.transferSelectionToSearch(after: captured) {
      checks += 1
      if scenario == "lateText" { fixture.searchValue = "busy" }
      if scenario == "lateField" { fixture.textField = AX.Handle() }
      if scenario == "lateSecure" { fixture.secureField = true }
      return scenario != "lost" && !(scenario == "lateLoss" && checks > 1)
    }
    #expect((result != nil) == (scenario == "success"))
    #expect(fixture.searchWrites.map { Array($0.utf8) } == (scenario == "success" ? [Array(literal.utf8)] : []))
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
            if scenario == "lateFocus" { fixture.systemFocus = fixture.first }
            else { fixture.owners[fixture.nested] = 77 }
          }
        }
        return nil
      }
    }
    #expect(try !session.matchesSelectionSearch(after: original, menuSucceeded: false))
    #expect(fixture.searchWrites.isEmpty)
  }
}

@Test(arguments: ["owned", "sourceChanged", "sourceRelaunch", "destinationRelaunch", "wrongPID", "noConsent",
                  "foreignFieldPID", "foreignWindowPID", "readbackPID",
                  "unownedSearch", "foreignSnapshot", "wrongWindow", "systemFocus", "occupied", "normalized",
                  "readbackRelaunch", "readbackFocus", "revoked", "missingReadback"])
func `cross application search requires independent destination evidence through readback`(_ scenario: String) throws {
  let queue = DispatchQueue(label: "HandoffFixture")
  try queue.sync {
    let fixture = Fixture()
    fixture.sharedWindow = true
    let source = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    let destination = try AX.Session(pid: 43, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { source.invalidate(); destination.invalidate() }
    let literal = "e\u{301}"
    fixture.textField = fixture.nested
    fixture.sourceSelection = literal
    let window = try #require(try source.focusedWindow())
    let selection = try #require(try source.textFocus(in: window, capturingSelection: true))
    if scenario == "sourceChanged" { fixture.sourceSelection = "other" }
    let stable = try source.matchesSelectionSearch(after: selection, menuSucceeded: false)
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
      case "missingReadback": throw AX.Failure(.noValue, operation: name)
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
    let attempted = ["owned", "normalized", "readbackRelaunch", "readbackFocus", "readbackPID", "revoked", "missingReadback"].contains(scenario)
    #expect(fixture.searchWrites.map { Array($0.utf8) } == (attempted ? [Array(literal.utf8)] : []))
  }
}

@Test(arguments: [false, true])
func `selection cannot follow another application on the same worker`(changeApplication: Bool) throws {
  let queue = DispatchQueue(label: "SelectionFixture")
  try queue.sync {
    let fixture = Fixture()
    fixture.sharedWindow = true
    fixture.textField = fixture.nested
    fixture.sourceSelection = "private"
    let source = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    let window = try #require(try source.focusedWindow())
    let focus = try #require(try source.textFocus(in: window, capturingSelection: true))
    source.invalidate()
    let destination = try AX.Session(pid: changeApplication ? 43 : 42, transport: fixture, timeout: 1, queue: queue, request: .init())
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
    #expect(try session.matchesSelectionSearch(after: source, menuSucceeded: picked) == ["match", "miss"].contains(scenario))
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

@Test(arguments: ["settings", "unrelated", "otherWindow", "foreign", "missing", "disabled", "wrongRole", "wrongSubrole", "noPress", "replaced", "lateSheet", "lostFocus"])
func `close control ownership does not establish Settings identity`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let identity = try session.windowIdentity(window)
    let host = fixture.second, button = fixture.first, other = fixture.nested
    var reads = 0
    fixture.advertisedActions = scenario == "noPress" ? [] : [kAXPressAction]
    fixture.attributeOverride = { name, element in
      switch name {
      case kAXFocusedWindowAttribute: return .element(scenario == "lostFocus" && reads > 0 ? other : host)
      case kAXChildrenAttribute: return .elements(scenario == "lateSheet" && reads > 0 ? [other] : [])
      case kAXRoleAttribute:
        if element == host { return .string(kAXWindowRole) }
        if element == other { return .string(kAXSheetRole) }
        return .string(scenario == "wrongRole" ? kAXMenuItemRole : kAXButtonRole)
      case kAXCloseButtonAttribute:
        reads += 1
        if scenario == "missing" { return nil }
        return .element(scenario == "replaced" && reads > 1 ? other : button)
      case kAXSubroleAttribute: return .string(scenario == "wrongSubrole" ? kAXZoomButtonSubrole : kAXCloseButtonSubrole)
      case kAXWindowAttribute: return .element(scenario == "otherWindow" ? other : host)
      case kAXEnabledAttribute: return .bool(scenario != "disabled")
      default: return nil
      }
    }
    let candidate = try session.verifiedCloseButton(for: identity) { _ in scenario != "foreign" }
    #expect((candidate != nil) == ["settings", "unrelated"].contains(scenario))
    #expect(fixture.pressedHandles.isEmpty)
  }
}

@Test(arguments: ["success", "existing", "miss", "unrelated", "extra", "wrongPane", "duplicatePane", "disabledPane",
                  "sameContents", "detachedPane", "notSelected", "otherParent", "duplicateChoice", "wrongChoice", "foreign", "stale", "noSelection",
                  "unconfirmed", "twoSelected", "replacedButton", "replacedPane", "replacedClose", "sheet", "lostFocus",
                  "lostOwner", "stillOpen", "lostOriginal", "wrongReturn", "foreignActive", "detachedActive", "changedActive"], ["Day", "Night"])
func `settings transition pins the pane choice and close control through restoration`(_ scenario: String, label: String) throws {
  try withGeometryFixture { fixture, session, original in
    let host = fixture.second, panel = AX.Handle(), close = AX.Handle(), selector = AX.Handle()
    let old = AX.Handle(), pane = AX.Handle(), button = AX.Handle(), other = AX.Handle(), replacement = AX.Handle()
    let sheet = AX.Handle(), sibling = AX.Handle()
    var opened = false
    var choiceReads = 0
    fixture.advertisedActions = [kAXPressAction]
    fixture.hitOverride = { _ in panel }
    let owner = try session.element(at: .zero)
    fixture.attributeOverride = { [unowned fixture] name, element in
      let count = fixture.pressedHandles.count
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
      case kAXRoleAttribute:
        if element == panel || element == host { return .string(kAXWindowRole) }
        if element == selector { return .string(kAXStaticTextRole) }
        if element == old || element == active { return .string(kAXGroupRole) }
        if element == sheet { return .string(kAXSheetRole) }
        return .string(kAXButtonRole)
      case kAXChildrenAttribute:
        if element == panel {
          if count == 2, scenario == "sheet" { return .elements([selector, sheet]) }
          if scenario == "duplicatePane" { return .elements([selector, selector, old]) }
          if count > 0, scenario == "detachedPane" { return .elements([selector]) }
          return .elements([selector, count == 0 || scenario == "sameContents" ? old : active])
        }
        if element == active {
          choiceReads += 1
          return .elements([count == 2 && scenario == "replacedButton" ? replacement : button,
                            scenario == "changedActive" && choiceReads > 1 ? replacement : other])
        }
        return .elements([])
      case kAXContentsAttribute: return .elements([count == 0 || scenario == "sameContents" ? old : active])
      case kAXParentAttribute:
        if element == button, scenario == "otherParent" { return .element(old) }
        if element == other, scenario == "detachedActive" { return .element(old) }
        return .element(element == selector || element == old || element == active ? panel : active)
      case kAXWindowAttribute: return .element(panel)
      case kAXSubroleAttribute: return .string(kAXCloseButtonSubrole)
      case kAXValueAttribute: return .string(scenario == "wrongPane" ? "Other" : "Options")
      case kAXDescriptionAttribute:
        return .string(scenario == "wrongChoice" || (element == other && scenario != "duplicateChoice") ||
          (element == replacement && scenario == "changedActive") ? "Other" : label)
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
    let result = try session.selectSettingsChoice(label, pane: "Options", open: {
      opened = true
      return scenario != "miss"
    }, settingsWindow: {
      if !opened { return scenario == "existing" ? owner : nil }
      if scenario == "unrelated" { return original }
      if scenario == "lostOwner", fixture.pressedHandles.count == 2 { return nil }
      return fixture.pressedHandles.count < 3 ? owner : nil
    }, owns: { element in
      if scenario == "foreign" { return try session.read(.role, of: element).rawValue != kAXGroupRole }
      if scenario == "foreignActive", try session.read(.role, of: element) == .button {
        return try session.read(.accessibilityDescription, of: element) != "Other"
      }
      return true
    }, isCurrent: { scenario != "stale" || fixture.pressedHandles.isEmpty })
    let expected: [AX.Handle] = switch scenario {
    case "success", "stillOpen", "lostOriginal", "wrongReturn": [selector, button, close]
    case "unconfirmed", "twoSelected", "replacedButton", "replacedPane", "replacedClose", "sheet", "lostFocus", "lostOwner": [selector, button]
    case "sameContents", "detachedPane", "notSelected", "otherParent", "duplicateChoice", "wrongChoice", "stale", "noSelection",
         "foreignActive", "detachedActive", "changedActive": [selector]
    default: []
    }
    #expect(result == (scenario == "success"))
    #expect(fixture.pressedHandles == expected)
    #expect(scenario != "existing" || !opened)
  }
}

@Test func `window identity rejects substitution and foreign workers`() throws {
  try withGeometryFixture { fixture, session, window in
    let identity = try session.windowIdentity(window)
    #expect(try session.matchesWindow(identity, window))
    fixture.sheets = [fixture.first]
    let other = try #require(try session.attachedSheets(of: window).first)
    #expect(try !session.matchesWindow(identity, other))
    try withGeometryFixture { _, another, candidate in
      let matched = try another.matchesWindow(identity, candidate)
      #expect(!matched)
    }
  }
}

@Test func `pinned window raise rechecks identity across transactions`() throws {
  let queue = DispatchQueue(label: "WindowIdentityFixture")
  try queue.sync {
    let fixture = Fixture()
    let initial = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    let identity = try initial.windowIdentity(#require(try initial.windows().first))
    initial.invalidate()
    let next = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { next.invalidate() }
    let rows = try next.windows()
    let stale = try next.raiseWindow(identity, matching: { $0 == rows[1] }, isCurrent: { true })
    let duplicate = try next.raiseWindow(identity, matching: { _ in true }, isCurrent: { true })
    let lost = try next.raiseWindow(identity, matching: { $0 == rows[0] }, isCurrent: { false })
    #expect(!stale && !duplicate && !lost && fixture.raisedHandles.isEmpty)
    let raised = try next.raiseWindow(identity, matching: { $0 == rows[0] }, isCurrent: { true })
    #expect(raised && fixture.raisedHandles == [fixture.first])
  }
}

@Test func `window ID candidate is absent without A native handle`() throws {
  try withGeometryFixture { _, session, window in
    let id = try session.windowIDCandidate(for: window)
    #expect(id == nil)
  }
}

@Test func `application menu bar supports typed enabled reads and pick`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let menu = try #require(try session.menuBar())
    let item = try #require(try session.children(of: menu).first)
    #expect(try session.read(.enabled, of: item))
    try session.perform(.pick, on: item)
  }
}

@Test func `focused child search preserves order and does not descend`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    return fixture
  })
  try await client.withFocusedElement { group in
    let first = try group.firstChild {
      try $0.read(.focused) || $0.read(.selected)
    }
    let url = try first?.read(.url)
    #expect(url?.lastPathComponent == "first")
    let nested = try group.firstChild { try $0.read(.url).lastPathComponent == "nested" }
    #expect(nested == nil)
  }
}

@Test func `readable children search skips unreadable node and keeps preorder`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.secondHasReadableChildren = true
    return fixture
  })
  try await client.withFocusedElement { root in
    var visited: [String] = []
    let match = try root.firstInSubtreeWithReadableChildren { node in
      try visited.append(node.read(.role) == .webArea ? node.read(.url).lastPathComponent : "root")
      return try node.read(.focused)
    }
    #expect(visited == ["root", "first", "second"])
    #expect(try match?.read(.url).lastPathComponent == "second")
  }
}

@Test func `readable children search reports budget exhaustion`() async {
  let client = AX.Client(makeTransport: { Fixture() })
  await #expect(throws: AX.Failure.self) {
    try await client.withFocusedElement { root in
      try root.firstInSubtreeWithReadableChildren(budget: .init(maximumNodes: 1)) { _ in false } != nil
    }
  }
}

@Test func `leaf search reads only leaves in depth first order`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.nestedHasReadableChildren = true
    fixture.secondHasReadableChildren = true
    return fixture
  })
  try await client.withFocusedElement { root in
    var visited: [String] = []
    let match = try root.firstLeaf { leaf in
      let path = try leaf.read(.url).lastPathComponent
      visited.append(path)
      return path == "second"
    }
    #expect(visited == ["nested", "second"])
    #expect(try match?.read(.url).lastPathComponent == "second")
  }
}

@Test func `leaf search does not treat unreadable children as A leaf`() async {
  let client = AX.Client(makeTransport: { Fixture() })
  await #expect(throws: AX.Failure.self) {
    try await client.withFocusedElement { root in
      try root.firstLeaf { _ in
        Issue.record("Unreadable children must not count as a leaf")
        return true
      } != nil
    }
  }
}

@Test func `selected direct child search stops at first match`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.focusOnApp = true
    fixture.selectBothDirectChildren = true
    return fixture
  })
  try await client.withFocusedElement { container in
    var inspected: [String] = []
    let child = try container.firstChild {
      try inspected.append($0.read(.url).lastPathComponent)
      return try $0.read(.selected)
    }
    #expect(try child?.read(.url).lastPathComponent == "first")
    #expect(inspected == ["first"])
  }
}

@Test func `press uses scoped element handle`() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.press")
  try queue.sync {
    let fixture = Fixture()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 0.25,
                                 queue: queue, request: AX.Request())
    defer { session.invalidate() }
    let target = try session.focusedElement()
    try session.perform(.press, on: target)
    #expect(fixture.pressedHandles == [fixture.first])
  }
}

@Test func `focused element can read empty selection and write replacement`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withFocusedElement { focused in
    #expect(try focused.read(.selectedText).isEmpty)
    try focused.write(.selectedText, value: "replacement")
    #expect(try focused.read(.selectedText) == "replacement")
  }
}

@Test func `focus and window relations share one session`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let focus = try session.focusedElement()
    let window = try #require(try session.focusedWindow())
    #expect(try session.parent(of: focus) == window)
    #expect(try session.parent(of: window) == nil)
  }
}

@Test func `hit test uses global coordinates and reads hit element`() async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    return fixture
  })

  let (role, frame) = try await client.withElement(at: point) { try ($0.read(.role), $0.frame()) }
  #expect(role == .webArea)
  #expect(frame == CGRect(x: -140, y: 40, width: 30, height: 10))
  #expect(frame.contains(point))
}

@Test func `session hit shares identity with traversed element`() async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    fixture.hitHasWindow = true
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let children = try session.children(of: session.application)
    let hit = try session.element(at: point)
    #expect(hit == children[0])
    #expect(hit != children[1])
    #expect(try session.window(containing: hit) == children[1])
    #expect(try session.read(.role, of: hit) == .webArea)
    #expect(throws: AX.Failure.self) { try session.element(at: .zero) }
  }
}

@Test(arguments: [false, true])
func `directional window hit resolves A window or its relationship`(direct: Bool) async throws {
  let point = CGPoint(x: -120.5, y: 44.25)
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = point
    fixture.hitIsWindow = direct
    fixture.hitHasWindow = !direct
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let windows = try session.windows()
    let hit = try session.window(at: point)
    #expect(hit == windows[direct ? 0 : 1])
    let other = try session.windows(in: 43)
    #expect(other.count == 1)
    #expect(other.allSatisfy { !windows.contains($0) })
  }
}

@Test func `directional window hit does not guess when the relationship is missing`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitPoint = .zero
    return fixture
  })
  try await client.withApplication(processIdentifier: 42) { session in
    let hit = try session.window(at: .zero)
    #expect(hit == nil)
  }
}

@Test func `bounded window enumeration rejects overflow`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    do {
      _ = try session.windows(limit: 1)
      Issue.record("Expected a window enumeration limit failure")
    } catch let error as AX.Failure {
      #expect(error.kind == .traversalLimitReached)
      #expect(error.operation == kAXWindowsAttribute)
    }
    #expect(try session.windows(limit: 2) == session.windows())
  }
}

@Test func `native decoder validates geometry without remote calls`() throws {
  var position = CGPoint(x: -140, y: 40)
  var size = CGSize(width: 30, height: 10)
  var range = CFRange(location: 0, length: 1)

  let axPosition = try #require(AXValueCreate(.cgPoint, &position))
  let axSize = try #require(AXValueCreate(.cgSize, &size))
  let axRange = try #require(AXValueCreate(.cfRange, &range))
  let positionAttribute = AX.Attribute<CGPoint>.position
  let sizeAttribute = AX.Attribute<CGSize>.size
  let decodedPosition = try AX.NativeTransport.decode(axPosition, operation: "AXPosition")
  #expect(try positionAttribute.decode(decodedPosition) == position)
  #expect(try sizeAttribute.decode(AX.NativeTransport.decode(axSize, operation: "AXSize")) == size)
  #expect(throws: AX.Failure.self) { try sizeAttribute.decode(decodedPosition) }
  let rangeValue = try AX.NativeTransport.decode(axRange, operation: kAXSelectedTextRangeAttribute)
  #expect(try AX.Attribute<NSRange>.selectedTextRange.decode(rangeValue) == NSRange(location: 0, length: 1))
  #expect(throws: AX.Failure.self) { try positionAttribute.decode(rangeValue) }
}

@Test(arguments: [0, 3])
func `focused element requests bounds for caret or selection`(_ length: Int) async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.selectedRange = NSRange(location: 4, length: length)
    return fixture
  })
  let bounds = try await client.withFocusedElement { focused in
    try focused.bounds(for: focused.read(.selectedTextRange))
  }
  #expect(bounds == CGRect(x: -140, y: 40, width: length * 8, height: 10))
}

@Test func `native decoder validates range and bounds payloads`() throws {
  let operation = kAXBoundsForRangeParameterizedAttribute
  var rect = CGRect(x: -200, y: -10, width: 0, height: 16)
  let value = try #require(AXValueCreate(.cgRect, &rect))
  guard case let .rect(bounds) = try AX.NativeTransport.decode(value, operation: operation) else {
    Issue.record("Expected typed bounds")
    return
  }

  #expect(bounds == rect)

  rect = CGRect(x: -1, y: -1, width: -1, height: -1)
  let sentinel = try #require(AXValueCreate(.cgRect, &rect))
  #expect(throws: AX.Failure.self) { try AX.NativeTransport.decode(sentinel, operation: operation) }
  var malformedRange = CFRange(location: -1, length: 0)
  let range = try #require(AXValueCreate(.cfRange, &malformedRange))
  #expect(throws: AX.Failure.self) { try AX.NativeTransport.decode(range, operation: kAXSelectedTextRangeAttribute) }
}

@Test func `hit test preserves no value and does not call operation`() async {
  let client = AX.Client(makeTransport: { Fixture() })
  do {
    try await client.withElement(at: .zero) { _ in Issue.record("Unexpected hit") }
    Issue.record("Expected hit-test failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .noValue)
    #expect(failure.operation == "elementAtPosition")
    #expect(failure.rawAXStatus == AXError.noValue.rawValue)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

@Test func `native hit test rejects invalid coordinates before AX call`() {
  #expect(throws: AX.Failure.self) {
    try AX.NativeTransport().element(at: CGPoint(x: CGFloat.infinity, y: 0))
  }
}

@Test func `missing selection is not an empty selection`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingSelection = true
    return fixture
  })
  do {
    _ = try await client.withFocusedElement { try $0.read(.selectedText) }
    Issue.record("Expected no selected text value")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .noValue)
    #expect(failure.operation == "AXSelectedText")
  }
}

@Test func `ordered windows and typed reads`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  let urls = try await client.withApplication(processIdentifier: 42) { session in
    try session.windows().map { try session.read(.url, of: $0).absoluteString }
  }
  #expect(urls == ["https://example.com/first", "https://example.com/second"])
}

@Test func `typed URL read rejects string`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.stringURL = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.read(.url, of: session.application)
    }
    Issue.record("Expected URL read to reject a string")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .malformedValue)
    #expect(failure.operation == "AXURL")
  }
}

@Test(arguments: [0, 1, 2])
func `focused selection requires one file in the focused window`(count: Int) async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.hitHasWindow = true
    fixture.selectedFiles = Array([fixture.nested, fixture.second].prefix(count))
    return fixture
  })
  let path = try await client.withApplication(processIdentifier: 42) { session in
    let window = try #require(try session.focusedWindow())
    return try? session.selectedFileURL(in: window)?.path
  }
  #expect(path == (count == 1 ? "/tmp/a file.png" : nil))
}

@Test func `root inclusion and preorder`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  let values = try await client.withApplication(processIdentifier: 42) { session in
    let root = try session.windows()[0]
    let included = try session.firstValue(of: .url, atRole: .webArea, under: root,
                                          includingRoot: true, missingValue: .skipNoValueOrUnsupported)
    let excluded = try session.firstValue(of: .url, atRole: .webArea, under: root,
                                          includingRoot: false, missingValue: .skipNoValueOrUnsupported)
    return [included?.lastPathComponent, excluded?.lastPathComponent]
  }
  #expect(values == ["first", "nested"])
}

@Test func `missing value prunes matched role but not siblings`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingFirstURL = true
    return fixture
  })
  let result = try await client.withApplication(processIdentifier: 42) { session in
    try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                           includingRoot: true, missingValue: .skipNoValueOrUnsupported)
  }
  #expect(result?.lastPathComponent == "second")
}

@Test func `failed enumeration preserves status`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failWindows = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { try $0.windows().count }
    Issue.record("Expected enumeration failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .cannotComplete)
    #expect(failure.rawAXStatus == -25204)
  }
}

@Test func `raise uses window handle and checks cancellation before dispatch`() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.raise")
  try queue.sync {
    let fixture = Fixture()
    let request = AX.Request()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 0.25,
                                 queue: queue, request: request)
    defer { session.invalidate() }
    let window = try #require(session.windows().first)

    try session.write(.main, value: true, to: window)
    #expect(fixture.mainHandle == fixture.first)
    try session.perform(.raise, on: window)
    #expect(fixture.raisedHandles == [fixture.first])

    request.cancel()
    #expect(throws: CancellationError.self) { try session.write(.main, value: false, to: window) }
    #expect(fixture.mainHandle == fixture.first)
    #expect(throws: CancellationError.self) { try session.perform(.raise, on: window) }
    #expect(fixture.raisedHandles == [fixture.first])
  }
}

@Test func `failed raise preserves status`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failRaise = true
    return fixture
  })
  do {
    try await client.withApplication(processIdentifier: 42) { session in
      let window = try #require(session.windows().first)
      try session.perform(.raise, on: window)
    }
    Issue.record("Expected raise failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .actionUnsupported)
    #expect(failure.operation == kAXRaiseAction)
    #expect(failure.rawAXStatus == AXError.actionUnsupported.rawValue)
  }
}

@Test func `timeout setup failure is not ignored`() async {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.failTimeout = true
    return fixture
  })
  await #expect(throws: AX.Failure.self) {
    try await client.withApplication(processIdentifier: 42) { _ in true }
  }
}

@Test func `malformed values are not missing`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.malformedRole = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                             includingRoot: true, missingValue: .skipNoValueOrUnsupported)
    }
    Issue.record("Expected malformed value failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .malformedValue)
  }
}

@Test func `cycles terminate and no match is nil`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.cycle = true
    return fixture
  })
  let result = try await client.withApplication(processIdentifier: 42) { session in
    try session.firstValue(of: .url, atRole: .button, under: session.application,
                           includingRoot: true, missingValue: .skipNoValueOrUnsupported)
  }
  #expect(result == nil)
}

@Test func `budget exhaustion is not no match`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(of: .url, atRole: .button, under: session.application,
                             includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                             budget: .init(maximumNodes: 1))
    }
    Issue.record("Expected budget failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .traversalLimitReached)
  }
}

@Test func `traversal budgets do not set timeouts on unvisited children`() throws {
  let queue = DispatchQueue(label: "AccessibilitySystemTests.traversal")
  try queue.sync {
    let fixture = Fixture()
    let session = try AX.Session(pid: 42, transport: fixture, timeout: 0.25,
                                 queue: queue, request: AX.Request())
    defer { session.invalidate() }

    for budget in [AX.TraversalBudget(maximumNodes: 1), .init(maximumDepth: 0)] {
      #expect(throws: AX.Failure.self) {
        try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                               includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                               budget: budget)
      }
      #expect(fixture.timeoutHandles == [fixture.app])
    }
    let match = try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                                       includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                                       budget: .init(maximumNodes: 2))
    #expect(match?.lastPathComponent == "first")
    #expect(fixture.timeoutHandles == [fixture.app, fixture.first])
  }
}

@Test func `element search prunes subtrees and preserves sibling order`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  let path = try await client.withApplication(processIdentifier: 42) { session in
    var visited: [String] = []
    let result = try session.firstElement(under: session.application, includingRoot: false,
                                          missingChildren: .skipNoValueOrUnsupported)
    { element in
      let path = try session.read(.url, of: element).lastPathComponent
      visited.append(path)
      return path == "first" ? .prune : .match
    }
    #expect(visited == ["first", "second"])
    return try result.map { try session.read(.url, of: $0).lastPathComponent }
  }
  #expect(path == "second")
}

@Test func `element search budget stops before calling visitor for another node`() async {
  let client = AX.Client(makeTransport: { Fixture() })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      let result = try session.firstElement(under: session.application, includingRoot: false,
                                            missingChildren: .skipNoValueOrUnsupported,
                                            budget: .init(maximumNodes: 1))
      { _ in
        Issue.record("Visitor called beyond node budget")
        return .match
      }
      return result != nil
    }
    Issue.record("Expected traversal limit failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .traversalLimitReached)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
}

@Test func `invalid timeout is rejected`() async {
  let client = AX.Client(configuration: .init(messagingTimeout: .zero), makeTransport: { Fixture() })
  await #expect(throws: AX.Failure.self) {
    try await client.withApplication(processIdentifier: 42) { _ in true }
  }
}

@Test func `cancellation before dispatch`() async {
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await AX.Client(makeTransport: { Fixture() })
      .withApplication(processIdentifier: 42) { _ in true }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func `cancellation during read is observed after IPC`() async {
  let (started, continuation) = AsyncStream<Void>.makeStream()
  let release = DispatchSemaphore(value: 0)
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.onRead = {
      continuation.yield(())
      release.wait()
    }
    return fixture
  })
  let task = Task {
    try await client.withApplication(processIdentifier: 42) { try $0.windows().count }
  }
  var iterator = started.makeAsyncIterator()
  _ = await iterator.next()
  task.cancel()
  release.signal()
  await #expect(throws: CancellationError.self) { try await task.value }
  continuation.finish()
}

@Test func `strict missing policy throws`() async throws {
  let client = AX.Client(makeTransport: {
    let fixture = Fixture()
    fixture.missingFirstURL = true
    return fixture
  })
  do {
    _ = try await client.withApplication(processIdentifier: 42) { session in
      try session.firstValue(of: .url, atRole: .webArea, under: session.application,
                             includingRoot: true, missingValue: .fail)
    }
    Issue.record("Expected missing-value failure")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .noValue)
  }
}

@Test func `expired and foreign elements are rejected`() async throws {
  let client = AX.Client(makeTransport: { Fixture() })
  try await client.withApplication(processIdentifier: 42) { session in
    let foreign = AX.Element(key: UUID(), scope: UUID())
    #expect(throws: AX.Failure.self) { try session.read(.role, of: foreign) }
    session.invalidate()
    #expect(throws: AX.Failure.self) { try session.windows() }
  }
}

@Test(arguments: ["visible", "all", "changed", "foreign", "unsupported"])
func `visible row scans require a stable subset and preserve nested duplicates`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, root in
    let outline = fixture.second, first = AX.Handle(), last = AX.Handle(), hidden = AX.Handle(), nested = AX.Handle()
    let rows = [first, hidden, last]
    var reads = 0
    fixture.attributeOverride = { name, node in
      if node == outline, name == kAXChildrenAttribute { return .elements(rows) }
      if node == outline, name == kAXVisibleRowsAttribute {
        reads += 1
        if scenario == "unsupported" { throw AX.Failure(.attributeUnsupported, operation: name) }
        if scenario == "foreign" { return .elements([nested]) }
        return .elements(scenario == "changed" && reads > 1 ? [first] : [first, last])
      }
      if name == kAXValueAttribute { return .string("Target") }
      throw AX.Failure(.invalidConfiguration, operation: name)
    }
    fixture.batch = { _, node in
      if node == last { return (.string(kAXRowRole), [nested]) }
      if node == hidden { #expect(scenario == "all") }
      return (.string(kAXStaticTextRole), [])
    }
    var matches = 0
    func scan() throws {
      try session.scanLabels(under: root, includingRoot: false, role: .staticText, attribute: .textValue,
                             budget: .controlSearch, visibleRowsOnly: scenario != "all") { _, _ in matches += 1 }
    }
    if scenario == "visible" || scenario == "all" {
      try scan()
      #expect(matches == (scenario == "visible" ? 2 : 3))
      #expect(reads == (scenario == "visible" ? 2 : 0))
    } else {
      #expect(throws: AX.Failure.self) { try scan() }
    }
  }
}

@Test func `large control scans batch each node and never skip a late duplicate`() throws {
  try withGeometryFixture { fixture, session, window in
    let nodes = (0 ..< 1500).map { _ in AX.Handle() }
    var requests = 0
    fixture.batch = { name, handle in
      requests += 1
      guard name == kAXDescriptionAttribute else { throw AX.Failure(.invalidConfiguration, operation: name) }

      if handle == fixture.second { return (nil, nodes) }
      return (handle == nodes.first || handle == nodes.last ? .string("Match") : nil, [])
    }
    defer { fixture.batch = nil }
    fixture.attributeOverride = { name, _ in throw AX.Failure(.invalidConfiguration, operation: name) }
    var matches = 0
    func scan(_ budget: AX.TraversalBudget) throws {
      try session.scanLabels(under: window, includingRoot: true, role: nil, attribute: .accessibilityDescription, budget: budget) { _, _ in
        matches += 1
      }
    }
    #expect(throws: AX.Failure.self) { try scan(.init()) }
    #expect(matches == 1)
    #expect(AX.TraversalBudget.controlSearch.elapsedLimit == .seconds(2))
    #expect(AX.TraversalBudget.sidebarSearch.elapsedLimit == .seconds(4))
    for budget in [AX.TraversalBudget.controlSearch, .sidebarSearch] {
      requests = 0
      matches = 0
      try scan(budget)
      #expect(matches == 2)
      #expect(requests == nodes.count + 1)
    }
  }
}

@Test(arguments: [false, true])
func `role-filtered scans read values only on matching roles and descend through other roles`(_ batched: Bool) throws {
  try withGeometryFixture { fixture, session, window in
    let root = fixture.second, child = fixture.first
    if batched {
      fixture.batch = { name, handle in
        guard name == kAXRoleAttribute else { throw AX.Failure(.invalidConfiguration, operation: name) }

        return handle == root ? (.string(kAXWindowRole), [child]) : (.string(kAXStaticTextRole), [])
      }
    }
    fixture.attributeOverride = { name, handle in
      if name == kAXValueAttribute, handle == child { return .string("Target") }
      if !batched, name == kAXRoleAttribute { return .string(handle == root ? kAXWindowRole : kAXStaticTextRole) }
      if !batched, name == kAXChildrenAttribute { return .elements(handle == root ? [child] : []) }
      throw AX.Failure(.invalidConfiguration, operation: name)
    }
    var labels = [String]()
    try session.scanLabels(under: window, includingRoot: true, role: .staticText, attribute: .textValue, budget: .controlSearch) { _, text in
      labels.append(text)
    }
    #expect(labels == ["Target"])
  }
}

@Test(arguments: [false, true])
func `rejected attribute batch requires separate label and children reads`(unreadable: Bool) throws {
  try withGeometryFixture { fixture, session, window in
    let root = fixture.second, child = fixture.first
    fixture.batch = { _, handle in
      if handle == root { throw AX.Failure(.other, operation: "scanAttributes", rawAXStatus: AXError.illegalArgument.rawValue) }
      return (.string("Target"), [])
    }
    fixture.attributeOverride = { name, handle in
      if handle == root, name == kAXDescriptionAttribute { return .string("Target") }
      if handle == root, name == kAXChildrenAttribute, !unreadable { return .elements([child]) }
      throw AX.Failure(.cannotComplete, operation: name)
    }
    var matches = 0
    do {
      try session.scanLabels(under: window, includingRoot: true, role: nil, attribute: .accessibilityDescription, budget: .controlSearch) { _, label in
        if label == "Target" { matches += 1 }
      }
      #expect(!unreadable && matches == 2)
    } catch let failure as AX.Failure {
      #expect(unreadable && failure.kind == .cannotComplete && failure.operation == kAXChildrenAttribute)
    }
  }
}

@Test func `batched AX errors cannot hide unreadable children or labels`() throws {
  let transport = AX.NativeTransport()
  var missing = AXError.attributeUnsupported, failed = AXError.cannotComplete
  let absent = try #require(AXValueCreate(.axError, &missing))
  let error = try #require(AXValueCreate(.axError, &failed))
  let pair = try transport.decodePair(kCFNull, absent, name: kAXDescriptionAttribute)
  #expect(pair.0 == nil && pair.1.isEmpty)
  for (label, children) in [(error as CFTypeRef, kCFNull as CFTypeRef), (absent, error)] {
    do {
      _ = try transport.decodePair(label, children, name: kAXDescriptionAttribute)
      Issue.record("Unreadable subtree treated as empty")
    } catch let failure as AX.Failure {
      #expect(failure.kind == .cannotComplete)
    }
  }
  #expect(throws: AX.Failure.self) { try transport.decodePair(absent, "bad" as CFString, name: kAXDescriptionAttribute) }
}

@Test func `depth and elapsed budgets throw`() async throws {
  for (budget, operation) in [(AX.TraversalBudget(maximumDepth: 0), "traversalDepth"),
                              (AX.TraversalBudget(maximumNodes: 1), "traversalNodes"),
                              (AX.TraversalBudget(elapsedLimit: .init(secondsComponent: 0, attosecondsComponent: 1)), "traversalDeadline")]
  {
    let client = AX.Client(makeTransport: { Fixture() })
    do {
      _ = try await client.withApplication(processIdentifier: 42) { session in
        try session.firstValue(of: .url, atRole: .button, under: session.application,
                               includingRoot: true, missingValue: .skipNoValueOrUnsupported,
                               budget: budget)
      }
      Issue.record("Expected budget exhaustion")
    } catch let failure as AX.Failure {
      #expect(failure.kind == .traversalLimitReached)
      #expect(failure.operation == operation)
    }
  }
}

@Test func `role decoder preserves an unrecognized role`() throws {
  let role = try AX.Attribute<AX.Role>.role.decode(.string("AXExampleCustomRole"))
  #expect(role.rawValue == "AXExampleCustomRole")
}

@Test func `native decoder validates CF types without remote calls`() throws {
  let decode = AX.NativeTransport.decode
  if case let .string(value) = try decode("AXWebArea" as CFString, "AXRole") {
    #expect(value == "AXWebArea")
  } else { Issue.record("Expected string") }
  let url = try #require(URL(string: "https://example.com"))
  if case let .url(value) = try decode(url as CFURL, "AXURL") {
    #expect(value == url)
  } else { Issue.record("Expected URL") }
  let element = AXUIElementCreateApplication(getpid())
  if case let .elements(values) = try decode([element] as CFArray, "AXChildren") {
    #expect(values.count == 1)
    #expect(values[0].native.map { CFEqual($0, element) } == true)
  } else { Issue.record("Expected elements") }
  if case let .elements(values) = try decode([] as CFArray, "AXChildren") {
    #expect(values.isEmpty)
  } else { Issue.record("Expected empty elements") }
  #expect(throws: AX.Failure.self) { try decode(nil, "AXURL") }
  do {
    let value = try decode(kCFBooleanTrue, "AXURL")
    _ = try AX.Attribute<URL>.url.decode(value)
    Issue.record("Expected decoder to reject a Boolean")
  } catch let failure as AX.Failure {
    #expect(failure.kind == .malformedValue)
    #expect(failure.operation == "AXURL")
  }
  #expect(try AX.Attribute<Bool>.focused.decode(decode(kCFBooleanTrue, "AXFocused")))
  #expect(try !AX.Attribute<Bool>.selected.decode(decode(kCFBooleanFalse, "AXSelected")))
  #expect(throws: AX.Failure.self) { try decode(["not an element"] as CFArray, "AXChildren") }
  #expect(throws: AX.Failure.self) { try decode([element, "not an element"] as CFArray, "AXChildren") }
}

private final class ConcurrencyProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var running = false
  func enter() {
    lock.withLock {
      #expect(!running)
      running = true
    }
  }

  func leave() { lock.withLock { running = false } }
}

@Test func `concurrent transactions are serialized off main`() async throws {
  let probe = ConcurrencyProbe()
  let client = AX.Client(makeTransport: { Fixture() })
  try await withThrowingTaskGroup(of: Bool.self) { group in
    for _ in 0 ..< 20 {
      group.addTask {
        try await client.withApplication(processIdentifier: 42) { session in
          probe.enter()
          defer { probe.leave() }
          #expect(!Thread.isMainThread)
          return try session.windows().count == 2
        }
      }
    }
    for try await success in group { #expect(success) }
  }
}
