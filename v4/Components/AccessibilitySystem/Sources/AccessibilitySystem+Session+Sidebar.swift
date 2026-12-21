import ApplicationServices
import Dispatch
import Foundation
import OSLog

public extension AccessibilitySystem.Session {
  func windows() throws -> [AccessibilitySystem.Element] {
    try checkpoint()
    return try elements(kAXWindowsAttribute, of: application)
  }

  /// Throws if the application reports more windows than the supplied limit.
  func windows(limit: Int) throws -> [AccessibilitySystem.Element] {
    let name = kAXWindowsAttribute
    guard limit > 0, limit < Int.max else { throw AccessibilitySystem.Failure(.invalidConfiguration, operation: name) }

    let handles = try transport.readElements(name, from: handle(for: application), limit: limit)
    try checkpoint()
    return try handles.map { try element($0) }
  }

  /// Reads another application's windows without leaving this transaction.
  func windows(in processIdentifier: Int32) throws -> [AccessibilitySystem.Element] {
    try checkpoint()
    return try elements(kAXWindowsAttribute, of: element(transport.application(processIdentifier)))
  }

  /// Hit-tests in AX global coordinates. The result shares identity with
  /// elements read from this session and expires with the transaction.
  func element(at point: CGPoint) throws -> AccessibilitySystem.Element {
    try checkpoint()
    return try element(transport.element(at: point))
  }

  /// Returns the hit element's window, or the element itself if it is a window.
  func window(at point: CGPoint) throws -> AccessibilitySystem.Element? {
    try window(containing: element(at: point))
  }

  func window(containing element: AccessibilitySystem.Element) throws -> AccessibilitySystem.Element? {
    if try read(.role, of: element) == .window { return element }
    return try relatedElement(kAXWindowAttribute, of: element)
  }

  /// An unverified candidate from the optional macOS compatibility bridge.
  /// A nil result means the element or OS did not provide an ID. Check
  /// the owner and any visibility requirements against fresh CG data.
  func windowIDCandidate(for window: AccessibilitySystem.Element) throws -> CGWindowID? {
    let handle = try handle(for: window)
    let candidate = AccessibilitySystem.WindowID.withLookup { lookup in handle.native.flatMap(lookup) }
    try checkpoint()
    return candidate ?? nil
  }

  func processIdentifier(of element: AccessibilitySystem.Element) throws -> pid_t {
    let pid = try transport.processIdentifier(of: handle(for: element))
    try checkpoint()
    return pid
  }

  #if DEBUG || WINDOW_FOCUS_VALIDATION
    /// Diagnostic candidates only, not verified CG associations. A nil array
    /// means the bridge is unavailable; nil entries mean individual lookups failed.
    func debugWindowIDCandidates() throws -> [CGWindowID?]? {
      try debugWindowIDCandidates(resolving: windows)
    }

    /// Returns unverified candidates in the supplied elements' order.
    func debugWindowIDCandidates(for windows: [AccessibilitySystem.Element]) throws -> [CGWindowID?]? {
      try debugWindowIDCandidates(resolving: { windows })
    }

    internal func debugWindowIDCandidates(
      resolving windows: () throws -> [AccessibilitySystem.Element],
    ) throws -> [CGWindowID?]? {
      try checkpoint()
      return try AccessibilitySystem.WindowID.withLookup { lookup in
        try windows().map { window in
          let id = try handle(for: window).native.flatMap(lookup)
          try checkpoint()
          return id
        }
      }
    }
  #endif

  func children(of element: AccessibilitySystem.Element) throws -> [AccessibilitySystem.Element] {
    try elements(kAXChildrenAttribute, of: element)
  }

  func sidebarRow(at index: Int, in outline: AccessibilitySystem.Element) throws -> AccessibilitySystem.Element? {
    let list = try handle(for: outline)
    let rows = try transport.readElements(
      kAXRowsAttribute,
      from: list,
      limit: AccessibilitySystem.TraversalBudget.controlSearch.maximumNodes,
    )
    try checkpoint()
    guard rows.indices.contains(index) else { return nil }

    let row = try element(rows[index])
    guard try verifiedParent(of: row, role: .init(rawValue: kAXRowRole), pid: processIdentifier(of: outline)) ==
      outline
    else {
      throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow")
    }

    return row
  }

  func verifiedParent(
    of child: AccessibilitySystem.Element,
    role: AccessibilitySystem.Role,
    pid: pid_t,
  ) throws -> AccessibilitySystem.Element {
    guard try processIdentifier(of: child) == pid else { throw AccessibilitySystem.Failure(
      .invalidElement,
      operation: "sidebarRow",
    ) }

    if let (actual, value) = try transport.roleAnd(kAXParentAttribute, of: handle(for: child)) {
      try checkpoint()
      guard case let .element(parent) = value else { throw AccessibilitySystem.Failure(
        .malformedValue,
        operation: "sidebarRow",
      ) }
      guard actual == role else { throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow") }

      return try element(parent)
    }
    guard try read(.role, of: child) == role, let parent = try parent(of: child) else {
      throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow")
    }

    return parent
  }

  func supportsSidebarSelection(in outline: AccessibilitySystem.Element) throws -> Bool {
    let selection = try sidebarSelection(in: handle(for: outline))
    try checkpoint()
    return selection != nil
  }

  internal func sidebarSelection(in list: AccessibilitySystem.Handle) throws -> [AccessibilitySystem.Handle]? {
    let name = kAXSelectedRowsAttribute
    guard try toleratingMissing(.skipNoValueOrUnsupported, { try transport.isSettable(name, on: list) }) == true
    else { return nil }

    // Some outlines advertise writable selection but cannot expose its current value.
    try checkpoint()
    do {
      return try transport.readElements(name, from: list, limit: 1)
    } catch let failure as AccessibilitySystem.Failure where failure.kind == .attributeUnsupported {
      return nil
    }
  }

  enum SidebarSelectionResult: Equatable, Sendable {
    case unsupported, unchanged, submitted, submittedUnconfirmed
  }

  /// `.submittedUnconfirmed` means the write may have taken effect but readback failed.
  func selectSidebarRow(
    containing label: AccessibilitySystem.Element,
    in outline: AccessibilitySystem.Element,
    requireOffscreen: Bool = false,
    expectedRowIndex: Int? = nil,
    verify: () throws -> Void,
    canSubmit: () throws -> Bool,
  ) throws -> SidebarSelectionResult {
    let list = try handle(for: outline)
    let name = kAXSelectedRowsAttribute
    guard let selection = try sidebarSelection(in: list) else { return .unsupported }

    let pid = try processIdentifier(of: outline)
    let row = try resolveSidebarRow(
      containing: label,
      in: outline,
      pid: pid,
      requireOffscreen: requireOffscreen,
      expectedRowIndex: expectedRowIndex,
    )
    guard selection != [row] else { return .unchanged }

    try verify()
    guard try resolveSidebarRow(
            containing: label,
            in: outline,
            pid: pid,
            requireOffscreen: requireOffscreen,
            expectedRowIndex: expectedRowIndex,
          ) == row, try transport.readElements(name, from: list, limit: 1) == selection,
          try canSubmit() else { throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow") }

    try checkpoint()
    let started = ContinuousClock.now
    try transport.selectRow(row, in: list)
    let written = ContinuousClock.now
    let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "UIElement")
    log.info("Sidebar write returned in \(String(describing: started.duration(to: written)), privacy: .public)")
    do {
      try checkpoint()
      guard try transport.readElements(name, from: list, limit: 1) == [row] else {
        return .submittedUnconfirmed
      }

      try checkpoint()
    } catch {
      return .submittedUnconfirmed
    }

    log.info("Sidebar readback in \(String(describing: written.duration(to: .now)), privacy: .public)")

    return .submitted
  }

  private func resolveSidebarRow(
    containing label: AccessibilitySystem.Element,
    in outline: AccessibilitySystem.Element,
    pid: pid_t,
    requireOffscreen: Bool,
    expectedRowIndex: Int?,
  ) throws -> AccessibilitySystem.Handle {
    let list = try handle(for: outline)
    try checkpoint()
    if let (role, enabled) = try transport.roleAnd(kAXEnabledAttribute, of: list) {
      try checkpoint()
      guard role == .outline, try AccessibilitySystem.Attribute<Bool>.enabled.decode(enabled) else {
        throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow")
      }
    } else {
      guard try read(.role, of: outline) == .outline, try read(.enabled, of: outline) else {
        throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow")
      }
    }

    let cell = try verifiedParent(of: label, role: .staticText, pid: pid)
    let row = try verifiedParent(of: cell, role: .cell, pid: pid)
    guard try verifiedParent(of: row, role: .init(rawValue: kAXRowRole), pid: pid) == outline else {
      throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow")
    }

    let candidate = try handle(for: row)
    let rows = try transport.readElements(
      kAXRowsAttribute,
      from: list,
      limit: AccessibilitySystem.TraversalBudget.controlSearch.maximumNodes,
    )
    guard rows.contains(candidate) else { throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow") }

    if let expectedRowIndex {
      guard rows.indices.contains(expectedRowIndex), rows[expectedRowIndex] == candidate else {
        throw AccessibilitySystem.Failure(.invalidElement, operation: "sidebarRow")
      }
    }
    if requireOffscreen {
      try checkpoint()
      let visible = try transport.readElements(
        kAXVisibleRowsAttribute,
        from: list,
        limit: AccessibilitySystem.TraversalBudget.controlSearch.maximumNodes,
      )
      guard !visible.isEmpty, !visible.contains(candidate), Set(visible).isSubset(of: Set(rows)) else {
        throw AccessibilitySystem.Failure(.invalidElement, operation: kAXVisibleRowsAttribute)
      }
    }
    return candidate
  }

  func attachedSheets(of window: AccessibilitySystem.Element) throws -> [AccessibilitySystem.Element] {
    try children(of: window).filter { try read(.role, of: $0).rawValue == kAXSheetRole }
  }

  func focusedElement() throws -> AccessibilitySystem.Element {
    try checkpoint()
    return try element(transport.focusedElement())
  }

  func focusedWindow() throws -> AccessibilitySystem.Element? {
    try relatedElement(kAXFocusedWindowAttribute, of: application)
  }

  func mainWindow() throws -> AccessibilitySystem.Element? {
    try relatedElement(kAXMainWindowAttribute, of: application)
  }

  func focusedElementInApplication() throws -> AccessibilitySystem.Element? {
    try relatedElement(kAXFocusedUIElementAttribute, of: application)
  }

  func windowIdentity(_ window: AccessibilitySystem.Element) throws -> WindowIdentity {
    try WindowIdentity(queue: queue, application: handle(for: application), window: handle(for: window))
  }

  func matchesWindow(_ identity: WindowIdentity, _ window: AccessibilitySystem.Element) throws -> Bool {
    guard identity.queue === queue, try handle(for: application) == identity.application else { return false }

    return try handle(for: window) == identity.window
  }

  /// Pin the source of a relative click without reading the editor's text.
  func pointerFocus(in window: AccessibilitySystem.Element) throws -> PointerFocus? {
    guard let field = try focusedElementInApplication(), try self.window(containing: field) == window,
          try focusedElement() == field,
          try toleratingMissing(.skipNoValueOrUnsupported, { try read(.subrole, of: field) }) !=
          kAXSecureTextFieldSubrole else { return nil }

    let range = try read(.role, of: field) == .textArea ? try read(.selectedTextRange, of: field) : nil
    let rect = try range.map { try bounds(for: $0, of: field) }
    // A split resize can move the trailing anchor without moving the caret.
    let frame = try range.map { _ in try CGRect(origin: read(.position, of: field), size: read(.size, of: field)) }
    guard try focusedWindow() == window, try focusedElementInApplication() == field,
          try focusedElement() == field else { return nil }

    return try PointerFocus(
      window: windowIdentity(window),
      element: handle(for: field),
      range: range,
      bounds: rect,
      editorFrame: frame,
    )
  }

  func matchesPointerFocus(
    _ source: PointerFocus,
    in window: AccessibilitySystem.Element,
    at point: CGPoint,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> Bool {
    guard try matchesWindow(source.window, window) else { return false }

    let hit = try element(at: point)
    guard try owns(hit), try self.window(containing: hit) == window,
          try toleratingMissing(.skipNoValueOrUnsupported, { try read(.subrole, of: hit) }) !=
          kAXSecureTextFieldSubrole,
          let current = try pointerFocus(in: window), try element(at: point) == hit else { return false }

    return current.element == source.element && current.range == source.range && current.bounds == source.bounds &&
      current.editorFrame == source.editorFrame
  }
}
