@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: [
  "selected",
  "batched",
  "changedParent",
  "wrongRole",
  "ignored",
  "unsupported",
  "unsupportedRead",
  "unsupportedAfterWrite",
  "foreign",
  "replaced",
  "cancelled",
  "multiple",
  "already",
  "focusLost",
  "offscreen",
  "scrolled",
  "reordered",
  "disabledOutline",
  "changedOutline",
  "malformedEnabled",
  "unreadableOutline",
  "cancelledBatch",
])
func `sidebar selection requires one verified row and checks the result`(_ scenario: String) throws {
  let request = AXS.Request()
  try withGeometryFixture(request: request) { fixture, session, outline in
    try SidebarSelectionFixture(scenario: scenario, request: request, fixture: fixture)
      .run(session: session, outline: outline)
  }
}

private final class SidebarSelectionFixture {
  let scenario: String
  let request: AXS.Request
  let fixture: Fixture
  let root: AXS.Handle
  let row: AXS.Handle
  let cell: AXS.Handle
  let label = AXS.Handle()
  let other = AXS.Handle()
  var offscreen: Bool { ["offscreen", "scrolled", "reordered"].contains(scenario) }
  var verified = false
  var rowReads = 0
  var ancestryReads = 0
  var outlineReads = 0

  init(scenario: String, request: AXS.Request, fixture: Fixture) {
    self.scenario = scenario
    self.request = request
    self.fixture = fixture
    root = fixture.second
    row = fixture.first
    cell = fixture.nested
  }

  func run(session: AXS.Session, outline: AXS.Element) throws {
    configureOutline()
    configureAncestry()
    configureAttributes()
    let target = try #require(session.children(of: outline).first)
    try checkPreflight(session: session, outline: outline)
    try selectAndCheck(session: session, outline: outline, target: target)
  }

  private func configureOutline() {
    guard scenario != "selected" else { return }

    fixture.outlineState = { [unowned self] handle in
      #expect(handle == root)
      outlineReads += 1
      if verified {
        switch scenario {
        case "disabledOutline": return (.outline, .bool(false))
        case "changedOutline": return (.scrollArea, .bool(true))
        case "malformedEnabled": return (.outline, .string("true"))
        case "unreadableOutline": throw AXS.Failure(.cannotComplete, operation: kAXEnabledAttribute)
        case "cancelledBatch": request.cancel()
        default: break
        }
      }
      return (.outline, .bool(true))
    }
  }

  private func configureAncestry() {
    guard ["batched", "changedParent", "wrongRole"].contains(scenario) else { return }

    fixture.ancestry = { [unowned self] node in
      ancestryReads += 1
      if node == label { return (.staticText, cell) }
      if node == cell { return (verified && scenario == "wrongRole" ? .staticText : .cell, row) }
      return (.init(rawValue: kAXRowRole), verified && scenario == "changedParent" ? other : root)
    }
  }

  private func configureAttributes() {
    fixture.settableAttributes[kAXSelectedRowsAttribute] = scenario != "unsupported"
    if scenario == "foreign" { fixture.owners[row] = 43 }
    fixture.attributeOverride = { [unowned self] name, node in
      let wrote = !fixture.selectedRowWrites.isEmpty
      return try readAttribute(name, node: node, wrote: wrote)
    }
  }

  private func readAttribute(_ name: String, node: AXS.Handle, wrote: Bool) throws -> AXS.ReadValue? {
    switch name {
    case kAXRoleAttribute: roleValue(for: node)
    case kAXChildrenAttribute: .elements([label])
    case kAXParentAttribute: parentValue(for: node)
    case kAXRowsAttribute: rowsValue()
    case kAXVisibleRowsAttribute: .elements(scenario == "scrolled" && verified ? [row] : [other])
    case kAXSelectedRowsAttribute: try selectedRowsValue(name: name, wrote: wrote)
    case kAXEnabledAttribute: .bool(true)
    default: nil
    }
  }

  private func roleValue(for node: AXS.Handle) -> AXS.ReadValue {
    if node != root { ancestryReads += 1 }
    let role = node == root ? kAXOutlineRole : node == row ? kAXRowRole : node == cell ? kAXCellRole : kAXStaticTextRole
    return .string(role)
  }

  private func parentValue(for node: AXS.Handle) -> AXS.ReadValue {
    ancestryReads += 1
    return .element(node == label ? cell : node == cell ? row : root)
  }

  private func rowsValue() -> AXS.ReadValue {
    rowReads += 1
    if scenario == "reordered", verified { return .elements([other, row]) }
    return .elements(scenario == "replaced" ? [] : [row, other])
  }

  private func selectedRowsValue(name: String, wrote: Bool) throws -> AXS.ReadValue {
    if scenario == "unsupportedRead" || (scenario == "unsupportedAfterWrite" && wrote) {
      throw AXS.Failure(.attributeUnsupported, operation: name)
    }
    if scenario == "multiple" { return .elements([row, cell]) }
    return .elements(scenario == "already" || (wrote && scenario != "ignored") ? [row] : [])
  }

  private func checkPreflight(session: AXS.Session, outline: AXS.Element) throws {
    if ["unsupported", "unsupportedRead", "offscreen"].contains(scenario) {
      #expect(try session.supportsSidebarSelection(in: outline) == (scenario == "offscreen"))
    }
    if offscreen {
      #expect(try session.sidebarRow(at: 0, in: outline) != nil)
      #expect(try session.sidebarRow(at: 2, in: outline) == nil)
    }
  }

  private func selectAndCheck(session: AXS.Session, outline: AXS.Element, target: AXS.Element) throws {
    func select() throws -> AXS.Session.SidebarSelectionResult {
      try session.selectSidebarRow(
        containing: target,
        in: outline,
        requireOffscreen: offscreen,
        expectedRowIndex: offscreen ? 0 : nil,
        verify: {
          verified = true
          if scenario == "cancelled" { throw CancellationError() }
        },
        canSubmit: { scenario != "focusLost" },
      )
    }
    try assertResult(select)
    assertCounts()
    let writes = ["selected", "batched", "ignored", "offscreen", "unsupportedAfterWrite"]
      .contains(scenario) ? [row] : []
    #expect(fixture.selectedRowWrites == writes)
  }

  private func assertResult(_ select: () throws -> AXS.Session.SidebarSelectionResult) throws {
    switch scenario {
    case "selected", "batched", "offscreen": #expect(try select() == .submitted)
    case "already": #expect(try select() == .unchanged)
    case "unsupported", "unsupportedRead":
      #expect(try select() == .unsupported)
      #expect(rowReads == 0 && !verified)
    case "unsupportedAfterWrite", "ignored": #expect(try select() == .submittedUnconfirmed)
    case "cancelled", "cancelledBatch": #expect(throws: CancellationError.self) { try select() }
    default: #expect(throws: AXS.Failure.self) { try select() }
    }
  }

  private func assertCounts() {
    if scenario == "selected" { #expect(ancestryReads == 12) }
    if scenario == "batched" { #expect(ancestryReads == 6 && outlineReads == 2) }
  }
}

@Test func `offscreen preflight cannot authorize a later selection or hide transport failure`() throws {
  try withGeometryFixture { fixture, session, outline in
    fixture.settableAttributes[kAXSelectedRowsAttribute] = true
    fixture.attributeOverride = { name, _ in name == kAXSelectedRowsAttribute ? .elements([]) : nil }
    #expect(try session.supportsSidebarSelection(in: outline))
    fixture.settableAttributes[kAXSelectedRowsAttribute] = false
    let result = try session.selectSidebarRow(
      containing: outline,
      in: outline,
      requireOffscreen: true,
      verify: { Issue.record("Unexpected verification") },
      canSubmit: { true },
    )
    #expect(result == .unsupported && fixture.selectedRowWrites.isEmpty)
    fixture.settableError = AXS.Failure(.cannotComplete, operation: kAXSelectedRowsAttribute)
    #expect(throws: AXS.Failure.self) { try session.supportsSidebarSelection(in: outline) }
  }
}
