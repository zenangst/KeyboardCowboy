import ApplicationServices
import Dispatch
import Foundation
import OSLog

public extension AccessibilitySystem.Session {
  /// Session-local AX observations, not evidence of click causality or permission to act.
  struct PlayerEvidence: Equatable {
    let window, player, parent: AccessibilitySystem.Element
    let pid: pid_t
    let document: Data
    let description: String
    let role: AccessibilitySystem.Role
    public let frame: CGRect
    var menu: AccessibilitySystem.Element?
  }

  /// Only a selected row hit at both the caret and gutter can supply row-specific menu evidence.
  internal func editorRow(
    at point: CGPoint,
    in window: AccessibilitySystem.Element,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> (PointerFocus, AccessibilitySystem.Element)? {
    guard try owns(window), try attachedSheets(of: window).isEmpty,
          let focus = try pointerFocus(in: window), focus.range?.length == 0, let rect = focus.bounds,
          rect.minY < point.y, point.y < rect.maxY else { return nil }

    let editor = try element(focus.element)
    let row = try element(at: point)
    guard try owns(editor), try owns(row), try read(.role, of: row).rawValue == kAXRowRole,
          try element(at: CGPoint(x: rect.midX, y: rect.midY)) == row,
          try parent(of: row) == editor, try self.window(containing: row) == window,
          try elements(kAXSelectedRowsAttribute, of: editor) == [row] else { return nil }

    return (focus, row)
  }

  func pendingRowMenu(
    at point: CGPoint,
    in window: AccessibilitySystem.Element,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> RowMenuSource? {
    guard let (focus, row) = try editorRow(at: point, in: window, owns: owns),
          try hasNoShownMenu(row) else { return nil }

    return try RowMenuSource(focus: focus, row: handle(for: row), point: point)
  }

  internal func hasNoShownMenu(_ owner: AccessibilitySystem.Element) throws -> Bool {
    guard try !children(of: owner).contains(where: { try read(.role, of: $0).rawValue == kAXMenuRole })
    else { return false }

    // An unsupported attribute is not evidence that no menu was showing.
    do {
      _ = try transport.read(kAXShownMenuUIElementAttribute, from: handle(for: owner))
      return false
    } catch let failure as AccessibilitySystem.Failure where failure.kind == .noValue {
      try checkpoint()
      return true
    } catch let failure as AccessibilitySystem.Failure where failure.kind == .attributeUnsupported {
      return false
    }
  }

  /// A shown menu must link back to its owner; a matching title is not sufficient.
  internal func ownedMenu(
    of owner: AccessibilitySystem.Element,
    in window: AccessibilitySystem.Element,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> AccessibilitySystem.Element? {
    guard try owns(owner), try self.window(containing: owner) == window,
          let menu = try relatedElement(kAXShownMenuUIElementAttribute, of: owner),
          try owns(menu), try parent(of: menu) == owner, try self.window(containing: menu) == window,
          try children(of: owner).filter({ try read(.role, of: $0).rawValue == kAXMenuRole }) == [menu],
          try focusedWindow() == window else { return nil }

    return menu
  }

  func focusedPlayer(description: String) throws -> AccessibilitySystem.Session.PlayerEvidence? {
    guard !description.isEmpty, let source = try playerSnapshot(description, showingMenu: false),
          try playerSnapshot(description, showingMenu: false) == source else { return nil }

    return source
  }

  func matchesPlayerHit(_ source: AccessibilitySystem.Session.PlayerEvidence, at point: CGPoint) throws -> Bool {
    let rect = source.frame
    guard rect.minX < point.x, point.x < rect.maxX, rect.minY < point.y, point.y < rect.maxY else { return false }

    for _ in 0 ..< 2 {
      guard try element(at: point) == source.player,
            try playerSnapshot(source.description, showingMenu: source.menu != nil) == source else { return false }
    }
    // A complete uniqueness scan can outlive the hit that preceded it.
    return try element(at: point) == source.player && focusedElement() == source.player &&
      focusedElementInApplication() == source.player && focusedWindow() == source
      .window && frame(of: source.player) == rect
  }

  /// Require a different, reciprocally linked menu on the same player, never a title-only match.
  func newPlayerMenu(
    after source: AccessibilitySystem.Session.PlayerEvidence,
  ) throws -> AccessibilitySystem.Session.PlayerEvidence? {
    guard let next = try playerSnapshot(source.description, showingMenu: true),
          next.menu != source.menu else { return nil }

    var expected = source
    expected.menu = next.menu
    guard next == expected, try playerSnapshot(source.description, showingMenu: true) == expected else { return nil }

    return next
  }

  internal func playerSnapshot(
    _ description: String,
    showingMenu: Bool,
  ) throws -> AccessibilitySystem.Session.PlayerEvidence? {
    let pid = try processIdentifier(of: application)
    func owns(_ node: AccessibilitySystem.Element) throws -> Bool { try processIdentifier(of: node) == pid }
    guard pid > 0, let window = try focusedWindow(), try owns(window), try read(.role, of: window) == .window,
          try attachedSheets(of: window).isEmpty, let player = try focusedElementInApplication(),
          try focusedElement() == player, try owns(player), try self.window(containing: player) == window,
          let parent = try parent(of: player), parent != player, try owns(parent),
          try self.window(containing: parent) == window,
          try children(of: parent).filter({ $0 == player }).count == 1 else { return nil }

    let document = try read(.document, of: window)
    let role = try read(.role, of: player)
    let frame = try frame(of: player)
    guard !document.isEmpty, frame.size.width > 0, frame.size.height > 0,
          [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite) else { return nil }

    var matches = [AccessibilitySystem.Element]()
    try scanLabels(
      under: window,
      includingRoot: false,
      role: nil,
      attribute: .accessibilityDescription,
      budget: .controlSearch,
    ) { node, label in
      if label.utf8.elementsEqual(description.utf8) { matches.append(node) }
    }
    guard matches == [player] else { return nil }

    let menu: AccessibilitySystem.Element?
    if showingMenu {
      guard let shown = try ownedMenu(of: player, in: window, owns: owns) else { return nil }

      menu = shown
    } else {
      guard try hasNoShownMenu(player) else { return nil }

      menu = nil
    }
    guard try focusedWindow() == window, try owns(window), try attachedSheets(of: window).isEmpty,
          try focusedElementInApplication() == player, try focusedElement() == player,
          try owns(player), try read(.role, of: player) == role, try self.window(containing: player) == window,
          try self.parent(of: player) == parent, try self.frame(of: player) == frame,
          try read(.accessibilityDescription, of: player).utf8.elementsEqual(description.utf8),
          try read(.document, of: window).utf8.elementsEqual(document.utf8) else { return nil }

    return PlayerEvidence(
      window: window,
      player: player,
      parent: parent,
      pid: pid,
      document: Data(document.utf8),
      description: description,
      role: role,
      frame: frame,
      menu: menu,
    )
  }

  /// Read-only: a row/menu relationship does not authorize an action or prove document revision.
  func shownRowMenu(
    after source: RowMenuSource,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> AccessibilitySystem.Element? {
    guard let window = try focusedWindow(), try matchesWindow(source.focus.window, window) else { return nil }

    func candidate() throws -> AccessibilitySystem.Element? {
      guard let (focus, row) = try editorRow(at: source.point, in: window, owns: owns),
            focus.element == source.focus.element, focus.range == source.focus.range,
            focus.bounds == source.focus.bounds,
            focus.editorFrame == source.focus.editorFrame, try handle(for: row) == source.row else { return nil }

      return try ownedMenu(of: row, in: window, owns: owns)
    }
    guard let menu = try candidate(), try candidate() == menu else { return nil }

    return menu
  }

  /// The caller must independently verify the original document revision and authorization for this single effect.
  func pressRowMenuText(
    _ value: String,
    in menu: AccessibilitySystem.Element,
    after source: RowMenuSource,
    owns: (AccessibilitySystem.Element) throws -> Bool,
    isCurrent: () throws -> Bool,
  ) throws -> Bool {
    func target() throws -> AccessibilitySystem.Element? {
      guard try isCurrent(), try shownRowMenu(after: source, owns: owns) == menu else { return nil }

      let matches = try children(of: menu).filter {
        try read(.role, of: $0).rawValue == kAXStaticTextRole && read(.textValue, of: $0)
          .utf8
          .elementsEqual(value.utf8)
      }
      guard matches.count == 1, let item = matches.first, try owns(item), try parent(of: item) == menu,
            let window = try window(containing: item), try matchesWindow(source.focus.window, window), try read(
              .enabled,
              of: item,
            ),
            try actionNames(on: item).contains(kAXPressAction) else { return nil }

      return item
    }
    guard !value.isEmpty, let item = try target(), try target() == item,
          try shownRowMenu(after: source, owns: owns) == menu, try isCurrent() else { return false }

    try perform(.press, on: item)
    return true
  }

  /// Verifies the window's own close control, not the purpose of the window or permission to close it.
  func verifiedCloseButton(
    for identity: WindowIdentity,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> AccessibilitySystem.Element? {
    guard let window = try focusedWindow(), try matchesWindow(identity, window), try owns(window),
          try read(.role, of: window) == .window, try attachedSheets(of: window).isEmpty,
          let button = try relatedElement(kAXCloseButtonAttribute, of: window), try owns(button),
          try read(.role, of: button) == .button, try read(.subrole, of: button) == kAXCloseButtonSubrole,
          try self.window(containing: button) == window, try read(.enabled, of: button),
          try actionNames(on: button).contains(kAXPressAction),
          try relatedElement(kAXCloseButtonAttribute, of: window) == button,
          try attachedSheets(of: window).isEmpty, try focusedWindow() == window else { return nil }

    return button
  }
}
