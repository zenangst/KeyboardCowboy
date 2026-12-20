import ApplicationServices
import Dispatch
import Foundation
import OSLog

public extension AccessibilitySystem {
  /// Worker-confined. Never retain a session beyond its transaction closure.
  final class Session {
    private let transport: any Transport
    private let timeout: Float
    private let queue: DispatchQueue
    private let request: Request
    private let scope = UUID()
    private var active = true
    private var traversalDeadline: ContinuousClock.Instant?
    private var identities: [Handle: UUID] = [:]
    private var handles: [UUID: Handle] = [:]
    public let application: Element

    convenience init(pid: Int32, transport: any Transport, timeout: Float,
                     queue: DispatchQueue, request: Request) throws
    {
      try self.init(
        root: transport.application(pid),
        transport: transport,
        timeout: timeout,
        queue: queue,
        request: request,
      )
    }

    init(root handle: Handle, transport: any Transport, timeout: Float,
         queue: DispatchQueue, request: Request) throws
    {
      self.transport = transport
      self.timeout = timeout
      self.queue = queue
      self.request = request
      let key = UUID()
      application = Element(key: key, scope: scope)
      try checkpoint()
      try transport.setTimeout(timeout, on: handle)
      try checkpoint()
      identities[handle] = key
      handles[key] = handle
    }

    func invalidate() {
      active = false
      identities.removeAll()
      handles.removeAll()
    }

    public func checkpoint() throws {
      dispatchPrecondition(condition: .onQueue(queue))
      guard active else { throw Failure(.expiredScope, operation: "session") }

      try request.check()
      if let traversalDeadline, ContinuousClock.now >= traversalDeadline {
        throw Failure(.traversalLimitReached, operation: "traversalDeadline")
      }
    }

    public func windows() throws -> [Element] {
      try checkpoint()
      return try elements(kAXWindowsAttribute, of: application)
    }

    /// Throws if the application reports more windows than the supplied limit.
    public func windows(limit: Int) throws -> [Element] {
      let name = kAXWindowsAttribute
      guard limit > 0, limit < Int.max else { throw Failure(.invalidConfiguration, operation: name) }

      let handles = try transport.readElements(name, from: handle(for: application), limit: limit)
      try checkpoint()
      return try handles.map { try element($0) }
    }

    /// Reads another application's windows without leaving this transaction.
    public func windows(in processIdentifier: Int32) throws -> [Element] {
      try checkpoint()
      return try elements(kAXWindowsAttribute, of: element(transport.application(processIdentifier)))
    }

    /// Hit-tests in AX global coordinates. The result shares identity with
    /// elements read from this session and expires with the transaction.
    public func element(at point: CGPoint) throws -> Element {
      try checkpoint()
      return try element(transport.element(at: point))
    }

    /// Returns the hit element's window, or the element itself if it is a window.
    public func window(at point: CGPoint) throws -> Element? {
      try window(containing: element(at: point))
    }

    public func window(containing element: Element) throws -> Element? {
      if try read(.role, of: element) == .window { return element }
      return try relatedElement(kAXWindowAttribute, of: element)
    }

    /// An unverified candidate from the optional macOS compatibility bridge.
    /// A nil result means the element or OS did not provide an ID. Check
    /// the owner and any visibility requirements against fresh CG data.
    public func windowIDCandidate(for window: Element) throws -> CGWindowID? {
      let handle = try handle(for: window)
      let candidate = WindowID.withLookup { lookup in handle.native.flatMap(lookup) }
      try checkpoint()
      return candidate ?? nil
    }

    public func processIdentifier(of element: Element) throws -> pid_t {
      let pid = try transport.processIdentifier(of: handle(for: element))
      try checkpoint()
      return pid
    }

    #if DEBUG || WINDOW_FOCUS_VALIDATION
      /// Diagnostic candidates only, not verified CG associations. A nil array
      /// means the bridge is unavailable; nil entries mean individual lookups failed.
      public func debugWindowIDCandidates() throws -> [CGWindowID?]? {
        try debugWindowIDCandidates(resolving: windows)
      }

      /// Returns unverified candidates in the supplied elements' order.
      public func debugWindowIDCandidates(for windows: [Element]) throws -> [CGWindowID?]? {
        try debugWindowIDCandidates(resolving: { windows })
      }

      private func debugWindowIDCandidates(resolving windows: () throws -> [Element]) throws -> [CGWindowID?]? {
        try checkpoint()
        return try WindowID.withLookup { lookup in
          try windows().map { window in
            let id = try handle(for: window).native.flatMap(lookup)
            try checkpoint()
            return id
          }
        }
      }
    #endif

    public func children(of element: Element) throws -> [Element] {
      try elements(kAXChildrenAttribute, of: element)
    }

    public func sidebarRow(at index: Int, in outline: Element) throws -> Element? {
      let list = try handle(for: outline)
      let rows = try transport.readElements(kAXRowsAttribute, from: list, limit: TraversalBudget.controlSearch.maximumNodes)
      try checkpoint()
      guard rows.indices.contains(index) else { return nil }

      let row = try element(rows[index])
      guard try verifiedParent(of: row, role: .init(rawValue: kAXRowRole), pid: processIdentifier(of: outline)) == outline else {
        throw Failure(.invalidElement, operation: "sidebarRow")
      }

      return row
    }

    public func verifiedParent(of child: Element, role: Role, pid: pid_t) throws -> Element {
      guard try processIdentifier(of: child) == pid else { throw Failure(.invalidElement, operation: "sidebarRow") }

      if let (actual, value) = try transport.roleAnd(kAXParentAttribute, of: handle(for: child)) {
        try checkpoint()
        guard case let .element(parent) = value else { throw Failure(.malformedValue, operation: "sidebarRow") }
        guard actual == role else { throw Failure(.invalidElement, operation: "sidebarRow") }

        return try element(parent)
      }
      guard try read(.role, of: child) == role, let parent = try parent(of: child) else {
        throw Failure(.invalidElement, operation: "sidebarRow")
      }

      return parent
    }

    public func supportsSidebarSelection(in outline: Element) throws -> Bool {
      let selection = try sidebarSelection(in: handle(for: outline))
      try checkpoint()
      return selection != nil
    }

    private func sidebarSelection(in list: Handle) throws -> [Handle]? {
      let name = kAXSelectedRowsAttribute
      guard try toleratingMissing(.skipNoValueOrUnsupported, { try transport.isSettable(name, on: list) }) == true else { return nil }

      // Some outlines advertise writable selection but cannot expose its current value.
      try checkpoint()
      do {
        return try transport.readElements(name, from: list, limit: 1)
      } catch let failure as Failure where failure.kind == .attributeUnsupported {
        return nil
      }
    }

    public enum SidebarSelectionResult: Equatable, Sendable {
      case unsupported, unchanged, submitted, submittedUnconfirmed
    }

    /// `.submittedUnconfirmed` means the write may have taken effect but readback failed.
    public func selectSidebarRow(containing label: Element, in outline: Element, requireOffscreen: Bool = false,
                                 expectedRowIndex: Int? = nil, verify: () throws -> Void,
                                 canSubmit: () throws -> Bool) throws -> SidebarSelectionResult
    {
      let list = try handle(for: outline)
      let name = kAXSelectedRowsAttribute
      guard let selection = try sidebarSelection(in: list) else { return .unsupported }

      let pid = try processIdentifier(of: outline)
      func resolve() throws -> Handle {
        try checkpoint()
        if let (role, enabled) = try transport.roleAnd(kAXEnabledAttribute, of: list) {
          try checkpoint()
          guard role == .outline, try Attribute<Bool>.enabled.decode(enabled) else { throw Failure(.invalidElement, operation: "sidebarRow") }
        } else {
          guard try read(.role, of: outline) == .outline, try read(.enabled, of: outline) else { throw Failure(.invalidElement, operation: "sidebarRow") }
        }

        let cell = try verifiedParent(of: label, role: .staticText, pid: pid)
        let row = try verifiedParent(of: cell, role: .cell, pid: pid)
        guard try verifiedParent(of: row, role: .init(rawValue: kAXRowRole), pid: pid) == outline else { throw Failure(.invalidElement, operation: "sidebarRow") }

        let candidate = try handle(for: row)
        let rows = try transport.readElements(kAXRowsAttribute, from: list, limit: TraversalBudget.controlSearch.maximumNodes)
        guard rows.contains(candidate) else { throw Failure(.invalidElement, operation: "sidebarRow") }

        if let expectedRowIndex {
          guard rows.indices.contains(expectedRowIndex), rows[expectedRowIndex] == candidate else {
            throw Failure(.invalidElement, operation: "sidebarRow")
          }
        }

        if requireOffscreen {
          try checkpoint()
          let visible = try transport.readElements(kAXVisibleRowsAttribute, from: list, limit: TraversalBudget.controlSearch.maximumNodes)
          guard !visible.isEmpty, !visible.contains(candidate), Set(visible).isSubset(of: Set(rows)) else {
            throw Failure(.invalidElement, operation: kAXVisibleRowsAttribute)
          }
        }

        return candidate
      }
      let row = try resolve()
      guard selection != [row] else { return .unchanged }

      try verify()
      guard try resolve() == row, try transport.readElements(name, from: list, limit: 1) == selection,
            try canSubmit() else { throw Failure(.invalidElement, operation: "sidebarRow") }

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

    public func attachedSheets(of window: Element) throws -> [Element] {
      try children(of: window).filter { try read(.role, of: $0).rawValue == kAXSheetRole }
    }

    public func focusedElement() throws -> Element {
      try checkpoint()
      return try element(transport.focusedElement())
    }

    public func focusedWindow() throws -> Element? {
      try relatedElement(kAXFocusedWindowAttribute, of: application)
    }

    public func mainWindow() throws -> Element? {
      try relatedElement(kAXMainWindowAttribute, of: application)
    }

    public func focusedElementInApplication() throws -> Element? {
      try relatedElement(kAXFocusedUIElementAttribute, of: application)
    }

    /// Only compare native handles on their originating client's worker.
    public struct WindowIdentity: @unchecked Sendable {
      fileprivate let queue: DispatchQueue
      fileprivate let application: Handle
      fileprivate let window: Handle
    }

    public func windowIdentity(_ window: Element) throws -> WindowIdentity {
      try WindowIdentity(queue: queue, application: handle(for: application), window: handle(for: window))
    }

    public func matchesWindow(_ identity: WindowIdentity, _ window: Element) throws -> Bool {
      guard identity.queue === queue, try handle(for: application) == identity.application else { return false }

      return try handle(for: window) == identity.window
    }

    public struct PointerFocus: @unchecked Sendable {
      fileprivate let window: WindowIdentity
      fileprivate let element: Handle
      fileprivate let range: NSRange?
      fileprivate let bounds: CGRect?
      fileprivate let editorFrame: CGRect?

      func matches(_ root: Handle, on worker: DispatchQueue) -> Bool {
        window.queue === worker && element == root
      }
    }

    /// Pin the source of a relative click without reading the editor's text.
    public func pointerFocus(in window: Element) throws -> PointerFocus? {
      guard let field = try focusedElementInApplication(), try self.window(containing: field) == window,
            try focusedElement() == field,
            try toleratingMissing(.skipNoValueOrUnsupported, { try read(.subrole, of: field) }) != kAXSecureTextFieldSubrole else { return nil }

      let range = try read(.role, of: field) == .textArea ? try read(.selectedTextRange, of: field) : nil
      let rect = try range.map { try bounds(for: $0, of: field) }
      // A split resize can move the trailing anchor without moving the caret.
      let frame = try range.map { _ in try CGRect(origin: read(.position, of: field), size: read(.size, of: field)) }
      guard try focusedWindow() == window, try focusedElementInApplication() == field, try focusedElement() == field else { return nil }

      return try PointerFocus(window: windowIdentity(window), element: handle(for: field), range: range, bounds: rect, editorFrame: frame)
    }

    public func matchesPointerFocus(_ source: PointerFocus, in window: Element, at point: CGPoint, owns: (Element) throws -> Bool) throws -> Bool {
      guard try matchesWindow(source.window, window) else { return false }

      let hit = try element(at: point)
      guard try owns(hit), try self.window(containing: hit) == window,
            try toleratingMissing(.skipNoValueOrUnsupported, { try read(.subrole, of: hit) }) != kAXSecureTextFieldSubrole,
            let current = try pointerFocus(in: window), try element(at: point) == hit else { return false }

      return current.element == source.element && current.range == source.range && current.bounds == source.bounds &&
        current.editorFrame == source.editorFrame
    }

    public struct RowMenuSource: @unchecked Sendable {
      fileprivate let focus: PointerFocus
      fileprivate let row: Handle
      fileprivate let point: CGPoint
    }

    /// Only a selected row hit at both the caret and gutter can supply row-specific menu evidence.
    private func editorRow(at point: CGPoint, in window: Element, owns: (Element) throws -> Bool) throws -> (PointerFocus, Element)? {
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

    public func pendingRowMenu(at point: CGPoint, in window: Element, owns: (Element) throws -> Bool) throws -> RowMenuSource? {
      guard let (focus, row) = try editorRow(at: point, in: window, owns: owns),
            try hasNoShownMenu(row) else { return nil }

      return try RowMenuSource(focus: focus, row: handle(for: row), point: point)
    }

    private func hasNoShownMenu(_ owner: Element) throws -> Bool {
      guard try !children(of: owner).contains(where: { try read(.role, of: $0).rawValue == kAXMenuRole }) else { return false }

      // An unsupported attribute is not evidence that no menu was showing.
      do {
        _ = try transport.read(kAXShownMenuUIElementAttribute, from: handle(for: owner))
        return false
      } catch let failure as Failure where failure.kind == .noValue {
        try checkpoint()
        return true
      } catch let failure as Failure where failure.kind == .attributeUnsupported {
        return false
      }
    }

    /// A shown menu must link back to its owner; a matching title is not sufficient.
    func ownedMenu(of owner: Element, in window: Element, owns: (Element) throws -> Bool) throws -> Element? {
      guard try owns(owner), try self.window(containing: owner) == window,
            let menu = try relatedElement(kAXShownMenuUIElementAttribute, of: owner),
            try owns(menu), try parent(of: menu) == owner, try self.window(containing: menu) == window,
            try children(of: owner).filter({ try read(.role, of: $0).rawValue == kAXMenuRole }) == [menu],
            try focusedWindow() == window else { return nil }

      return menu
    }

    /// Session-local AX observations, not evidence of click causality or permission to act.
    public struct PlayerEvidence: Equatable {
      fileprivate let window, player, parent: Element
      fileprivate let pid: pid_t
      fileprivate let document: Data
      fileprivate let description: String
      fileprivate let role: Role
      public let frame: CGRect
      fileprivate(set) var menu: Element?
    }

    public func focusedPlayer(description: String) throws -> PlayerEvidence? {
      guard !description.isEmpty, let source = try playerSnapshot(description, showingMenu: false),
            try playerSnapshot(description, showingMenu: false) == source else { return nil }

      return source
    }

    public func matchesPlayerHit(_ source: PlayerEvidence, at point: CGPoint) throws -> Bool {
      let rect = source.frame
      guard rect.minX < point.x, point.x < rect.maxX, rect.minY < point.y, point.y < rect.maxY else { return false }

      for _ in 0 ..< 2 {
        guard try element(at: point) == source.player,
              try playerSnapshot(source.description, showingMenu: source.menu != nil) == source else { return false }
      }
      // A complete uniqueness scan can outlive the hit that preceded it.
      return try element(at: point) == source.player && focusedElement() == source.player &&
        focusedElementInApplication() == source.player && focusedWindow() == source.window && frame(of: source.player) == rect
    }

    /// Require a different, reciprocally linked menu on the same player, never a title-only match.
    public func newPlayerMenu(after source: PlayerEvidence) throws -> PlayerEvidence? {
      guard let next = try playerSnapshot(source.description, showingMenu: true), next.menu != source.menu else { return nil }

      var expected = source
      expected.menu = next.menu
      guard next == expected, try playerSnapshot(source.description, showingMenu: true) == expected else { return nil }

      return next
    }

    private func playerSnapshot(_ description: String, showingMenu: Bool) throws -> PlayerEvidence? {
      let pid = try processIdentifier(of: application)
      func owns(_ node: Element) throws -> Bool { try processIdentifier(of: node) == pid }
      guard pid > 0, let window = try focusedWindow(), try owns(window), try read(.role, of: window) == .window,
            try attachedSheets(of: window).isEmpty, let player = try focusedElementInApplication(),
            try focusedElement() == player, try owns(player), try self.window(containing: player) == window,
            let parent = try parent(of: player), parent != player, try owns(parent),
            try self.window(containing: parent) == window, try children(of: parent).filter({ $0 == player }).count == 1 else { return nil }

      let document = try read(.document, of: window)
      let role = try read(.role, of: player)
      let frame = try frame(of: player)
      guard !document.isEmpty, frame.size.width > 0, frame.size.height > 0,
            [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite) else { return nil }

      var matches = [Element]()
      try scanLabels(under: window, includingRoot: false, role: nil, attribute: .accessibilityDescription, budget: .controlSearch) { node, label in
        if label.utf8.elementsEqual(description.utf8) { matches.append(node) }
      }
      guard matches == [player] else { return nil }

      let menu: Element?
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

      return PlayerEvidence(window: window, player: player, parent: parent, pid: pid, document: Data(document.utf8),
                            description: description, role: role, frame: frame, menu: menu)
    }

    /// Read-only: a row/menu relationship does not authorize an action or prove document revision.
    public func shownRowMenu(after source: RowMenuSource, owns: (Element) throws -> Bool) throws -> Element? {
      guard let window = try focusedWindow(), try matchesWindow(source.focus.window, window) else { return nil }

      func candidate() throws -> Element? {
        guard let (focus, row) = try editorRow(at: source.point, in: window, owns: owns),
              focus.element == source.focus.element, focus.range == source.focus.range, focus.bounds == source.focus.bounds,
              focus.editorFrame == source.focus.editorFrame, try handle(for: row) == source.row else { return nil }

        return try ownedMenu(of: row, in: window, owns: owns)
      }
      guard let menu = try candidate(), try candidate() == menu else { return nil }

      return menu
    }

    /// The caller must independently verify the original document revision and authorization for this single effect.
    public func pressRowMenuText(_ value: String, in menu: Element, after source: RowMenuSource,
                                 owns: (Element) throws -> Bool, isCurrent: () throws -> Bool) throws -> Bool
    {
      func target() throws -> Element? {
        guard try isCurrent(), try shownRowMenu(after: source, owns: owns) == menu else { return nil }

        let matches = try children(of: menu).filter {
          try read(.role, of: $0).rawValue == kAXStaticTextRole && read(.textValue, of: $0).utf8.elementsEqual(value.utf8)
        }
        guard matches.count == 1, let item = matches.first, try owns(item), try parent(of: item) == menu,
              let window = try window(containing: item), try matchesWindow(source.focus.window, window), try read(.enabled, of: item),
              try actionNames(on: item).contains(kAXPressAction) else { return nil }

        return item
      }
      guard !value.isEmpty, let item = try target(), try target() == item,
            try shownRowMenu(after: source, owns: owns) == menu, try isCurrent() else { return false }

      try perform(.press, on: item)
      return true
    }

    /// Verifies the window's own close control, not the purpose of the window or permission to close it.
    public func verifiedCloseButton(for identity: WindowIdentity, owns: (Element) throws -> Bool) throws -> Element? {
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

    /// The independent provider must throw on uncertainty; nil means confirmed absence. Never retry a partial change.
    func selectSettingsChoice(_ description: String, pane title: String, open: () throws -> Bool,
                              settingsWindow: () throws -> Element?, owns: (Element) throws -> Bool,
                              isCurrent: () -> Bool) throws -> Bool
    {
      guard !title.isEmpty, !description.isEmpty, isCurrent(), let original = try focusedWindow(), try owns(original),
            try attachedSheets(of: original).isEmpty, let before = try uniqueWindowHandles(),
            try before.contains(handle(for: original)), try settingsWindow() == nil,
            try uniqueWindowHandles() == before, try focusedWindow() == original, isCurrent(), try open(),
            isCurrent(), let window = try settingsWindow(), try !before.contains(handle(for: window)) else { return false }

      let expected = try before.union([handle(for: window)])
      let identity = try windowIdentity(window)
      guard let close = try verifiedCloseButton(for: identity, owns: owns) else { return false }

      func current() throws -> Bool {
        try isCurrent() && settingsWindow() == window && uniqueWindowHandles() == expected &&
          verifiedCloseButton(for: identity, owns: owns) == close && isCurrent()
      }
      func pressable(_ item: Element, under parent: Element) throws -> Bool {
        try owns(item) && self.parent(of: item) == parent && self.window(containing: item) == window &&
          read(.enabled, of: item) && actionNames(on: item).contains(kAXPressAction)
      }
      func pane(selected: Bool) throws -> (selector: Element, contents: Element)? {
        guard try current() else { return nil }

        let children = try children(of: window)
        let selectors = try children.filter {
          try read(.role, of: $0).rawValue == kAXStaticTextRole && read(.textValue, of: $0) == title
        }
        let contents = try elements(kAXContentsAttribute, of: window)
        guard selectors.count == 1, let selector = selectors.first, try pressable(selector, under: window),
              try read(.selected, of: selector) == selected, contents.count == 1, let group = contents.first,
              children.filter({ $0 == group }).count == 1, try owns(group), try read(.role, of: group).rawValue == kAXGroupRole,
              try parent(of: group) == window, try self.window(containing: group) == window else { return nil }

        return (selector, group)
      }
      guard let initial = try pane(selected: false), let confirmed = try pane(selected: false),
            initial == confirmed, try current() else { return false }

      try perform(.press, on: initial.selector)
      func choice(selected: Bool) throws -> (group: Element, button: Element, active: Element)? {
        guard let (selector, group) = try pane(selected: true), selector == initial.selector,
              group != initial.contents else { return nil }

        let buttons = try children(of: group).filter { try read(.role, of: $0) == .button }
        let matches = try buttons.filter { try read(.accessibilityDescription, of: $0) == description }
        let active = try buttons.filter { try read(.selected, of: $0) }
        guard matches.count == 1, let button = matches.first, button != close, try pressable(button, under: group),
              active.count == 1, let currentChoice = active.first, (currentChoice == button) == selected,
              currentChoice != close, try owns(currentChoice), try parent(of: currentChoice) == group,
              try self.window(containing: currentChoice) == window else { return nil }

        return (group, button, currentChoice)
      }
      guard let target = try choice(selected: false), let verified = try choice(selected: false),
            target == verified, try current() else { return false }

      try perform(.press, on: target.button)
      guard let result = try choice(selected: true), result.group == target.group, result.button == target.button,
            let final = try choice(selected: true), final == result, try current() else { return false }

      try perform(.press, on: close)
      return try isCurrent() && settingsWindow() == nil && uniqueWindowHandles() == before &&
        focusedWindow() == original && owns(original) && attachedSheets(of: original).isEmpty && isCurrent()
    }

    public struct TabTransition: @unchecked Sendable {
      fileprivate let window: WindowIdentity
      fileprivate let group: Handle
      fileprivate let tab: Handle
      fileprivate let previousPane: Handle
      fileprivate let title: String
    }

    /// A menu title alone cannot establish which pane owns a button.
    private func namedTab(_ title: String, in window: Element, selected: Bool, owns: (Element) throws -> Bool) throws -> (Element, Element)? {
      guard try focusedWindow() == window, try owns(window), try attachedSheets(of: window).isEmpty else { return nil }

      var matches: [(Element, Element)] = []
      _ = try firstElement(under: window, includingRoot: false, missingChildren: .skipNoValueOrUnsupported) { group in
        guard try read(.role, of: group).rawValue == kAXTabGroupRole else { return .descend }

        let tabs = try elements(kAXTabsAttribute, of: group)
        for tab in tabs where try read(.title, of: tab) == title {
          matches.append((group, tab))
        }
        return .descend
      }
      guard matches.count == 1, let (group, tab) = matches.first,
            try owns(group), try owns(tab), try self.window(containing: group) == window,
            try parent(of: tab) == group, try self.window(containing: tab) == window,
            try read(.enabled, of: tab), try read(.selected, of: tab) == selected else { return nil }

      let active = try elements(kAXTabsAttribute, of: group).filter { try read(.selected, of: $0) }
      guard active.count == 1, (active.first == tab) == selected else { return nil }

      return (group, tab)
    }

    public func pendingTab(_ title: String, in window: Element, owns: (Element) throws -> Bool) throws -> TabTransition? {
      guard let (group, tab) = try namedTab(title, in: window, selected: false, owns: owns) else { return nil }

      let contents = try elements(kAXContentsAttribute, of: group)
      guard contents.count == 1, let pane = contents.first, try owns(pane), try parent(of: pane) == group else { return nil }

      return try TabTransition(window: windowIdentity(window), group: handle(for: group), tab: handle(for: tab), previousPane: handle(for: pane), title: title)
    }

    public func pressTabButton(_ title: String, after transition: TabTransition, owns: (Element) throws -> Bool, isCurrent: () -> Bool) throws -> Bool {
      func target() throws -> (pane: Element, button: Element)? {
        guard isCurrent(), let window = try focusedWindow(), try matchesWindow(transition.window, window),
              let (group, tab) = try namedTab(transition.title, in: window, selected: true, owns: owns),
              try handle(for: group) == transition.group, try handle(for: tab) == transition.tab else { return nil }

        let contents = try elements(kAXContentsAttribute, of: group)
        guard contents.count == 1, let pane = contents.first, try owns(pane), try parent(of: pane) == group,
              try handle(for: pane) != transition.previousPane,
              try read(.role, of: pane).rawValue == kAXGroupRole, try self.window(containing: pane) == window else { return nil }

        let buttons = try children(of: pane).filter {
          try read(.role, of: $0) == .button && read(.title, of: $0) == title
        }
        guard buttons.count == 1, let button = buttons.first, try owns(button), try parent(of: button) == pane,
              try self.window(containing: button) == window, try read(.enabled, of: button),
              try actionNames(on: button).contains(kAXPressAction) else { return nil }

        return (pane, button)
      }
      guard let first = try target(), let second = try target(), second == first, isCurrent() else { return false }

      try perform(.press, on: first.button)
      return true
    }

    public func raiseWindow(_ identity: WindowIdentity, matching: (Element) throws -> Bool, isCurrent: () -> Bool) throws -> Bool {
      let candidates = try windows(limit: 128).filter(matching)
      guard candidates.count == 1, let window = candidates.first,
            try matchesWindow(identity, window), isCurrent() else { return false }

      try perform(.raise, on: window)
      return true
    }

    /// Opaque across transactions. Only the originating client's serial worker can compare the handle.
    public struct TextFocus: @unchecked Sendable {
      fileprivate let queue: DispatchQueue
      fileprivate let application: Handle
      fileprivate let field: Handle
      fileprivate let window: Handle
      fileprivate var selection: String?
      fileprivate var selectionRange: NSRange?
    }

    private func ownsTextFocus(_ field: Element, in window: Element) throws -> Bool {
      let pid = try processIdentifier(of: application)
      return try processIdentifier(of: window) == pid && processIdentifier(of: field) == pid &&
        focusedWindow() == window && focusedElementInApplication() == field && focusedElement() == field
    }

    public func textFocus(in window: Element, capturingSelection: Bool = false, isCurrent: () -> Bool = { true }) throws -> TextFocus? {
      try textFocus(in: window, capturingSelection: capturingSelection, matching: nil, isCurrent: isCurrent)
    }

    private func textFocus(in window: Element, capturingSelection: Bool, matching source: TextFocus?, isCurrent: () -> Bool) throws -> TextFocus? {
      guard let field = try focusedElementInApplication(), try self.window(containing: field) == window,
            try [.textField, .textArea].contains(read(.role, of: field)),
            try read(.enabled, of: field) else { return nil }

      let subrole = try toleratingMissing(.skipNoValueOrUnsupported) { try read(.subrole, of: field) }
      guard subrole != kAXSecureTextFieldSubrole else { return nil }

      var focus = try TextFocus(queue: queue, application: handle(for: application), field: handle(for: field), window: handle(for: window))
      if capturingSelection {
        func stillOwned() throws -> Bool {
          try matchesTextFocus(focus, in: window) && ownsTextFocus(field, in: window) && isCurrent()
        }
        guard source == nil || source?.field == focus.field, isCurrent(), try ownsTextFocus(field, in: window) else { return nil }

        let range = try read(.selectedTextRange, of: field)
        guard range.location >= 0, range.length > 0, range.location <= Int.max - range.length,
              source == nil || source?.selectionRange == range, try stillOwned() else { return nil }

        let value = try read(.selectedText, of: field)
        guard range.length == value.utf16.count,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains),
              try stillOwned(),
              try read(.selectedText, of: field).utf8.elementsEqual(value.utf8),
              try read(.selectedTextRange, of: field) == range, try stillOwned() else { return nil }

        focus.selection = value
        focus.selectionRange = range
      }
      return focus
    }

    public struct AddressTransition: @unchecked Sendable {
      public let id = UUID()
      fileprivate let profile: UUID
      fileprivate let source: WindowIdentity
      fileprivate let field: Handle
      fileprivate let windows: Set<Handle>
    }

    private func uniqueWindowHandles() throws -> Set<Handle>? {
      let handles = try windows(limit: 128).map { try handle(for: $0) }
      let unique = Set(handles)
      return unique.count == handles.count ? unique : nil
    }

    struct SearchTransition: @unchecked Sendable {
      enum Command { case openQuickly, spotlight }
      typealias Process = (pid: pid_t, launchDate: Date)
      typealias Destination = (request: UUID, command: Command, process: Process, window: Element, field: Element)

      let id = UUID()
      fileprivate let command: Command
      fileprivate let process: Process
      fileprivate let queue: DispatchQueue
      fileprivate let application: Handle
      fileprivate let windows: Set<Handle>
      fileprivate let field: Handle?
    }

    struct SpotlightCopy {
      typealias Version = (board: UUID, changeCount: Int)
      typealias Receipt = (request: UUID, writer: SearchTransition.Process, version: Version)

      let id = UUID()
      fileprivate let source: SearchTransition.Process
      fileprivate let expected: Version
      fileprivate let selection: String

      // A change count and matching bytes alone cannot identify the writer.
      func matches(currentProcess: () -> SearchTransition.Process?, isCurrent: () -> Bool,
                   version: () -> Version?, receipt: () -> Receipt?, utf8Items: () -> [Data]?) -> Bool {
        func owned() -> Bool {
          guard isCurrent(), let process = currentProcess(), process == source,
                let evidence = receipt(), evidence.request == id, evidence.writer == source, evidence.version == expected,
                let current = version(), current == expected else { return false }

          return isCurrent()
        }
        guard owned(), let items = utf8Items(), items.count == 1, items[0].elementsEqual(selection.utf8) else { return false }

        return owned()
      }
    }

    func pendingSpotlightCopy(from focus: TextFocus, currentProcess: () -> SearchTransition.Process?,
                              isCurrent: () -> Bool, version: () -> SpotlightCopy.Version?) throws -> SpotlightCopy? {
      guard isCurrent(), let source = currentProcess(), source.pid > 0, source.launchDate.timeIntervalSinceReferenceDate.isFinite,
            try processIdentifier(of: application) == source.pid, let selection = focus.selection,
            let before = version(), before.changeCount >= 0, before.changeCount < Int.max,
            try matchesSelectionSearch(after: focus, menuSucceeded: false, isCurrent: isCurrent),
            let after = version(), after == before, let current = currentProcess(), current == source, isCurrent() else { return nil }

      return SpotlightCopy(source: source, expected: (before.board, before.changeCount + 1), selection: selection)
    }

    /// Observe the destination process before the command, including a windowless search helper.
    func pendingSearchTransition(_ command: SearchTransition.Command,
                                 currentProcess: () -> SearchTransition.Process?) throws -> SearchTransition? {
      guard let process = currentProcess(), process.pid > 0, process.launchDate.timeIntervalSinceReferenceDate.isFinite,
            try processIdentifier(of: application) == process.pid, let windows = try uniqueWindowHandles() else { return nil }

      let field = try focusedElementInApplication()
      guard try uniqueWindowHandles() == windows, try focusedElementInApplication() == field,
            let current = currentProcess(), current == process else { return nil }

      return try SearchTransition(command: command, process: process, queue: queue, application: handle(for: application),
                                  windows: windows, field: field.map { try handle(for: $0) })
    }

    /// Read-only. Neither focus nor an empty search field identifies the command that opened it.
    func matchesSearchDestination(after transition: SearchTransition, currentProcess: () -> SearchTransition.Process?, isCurrent: () -> Bool,
                                  destination: () -> SearchTransition.Destination?) throws -> Bool {
      guard isCurrent(), transition.queue === queue, try handle(for: application) == transition.application,
            let expected = destination(), expected.request == transition.id, expected.command == transition.command,
            expected.process == transition.process else { return false }

      let window = expected.window, field = expected.field
      let budget = TraversalBudget.controlSearch
      let deadline = ContinuousClock.now + budget.elapsedLimit
      func current() -> Bool {
        guard let process = currentProcess(), process == transition.process, let evidence = destination() else { return false }

        return evidence.request == expected.request && evidence.command == expected.command && evidence.process == process &&
          evidence.window == window && evidence.field == field && isCurrent() && ContinuousClock.now < deadline
      }
      guard current() else { return false }

      let id = try handle(for: window)
      guard !transition.windows.contains(id), try handle(for: field) != transition.field else { return false }

      let windows = transition.windows.union([id])
      func ancestry() throws -> [Element]? {
        guard current(), try processIdentifier(of: application) == transition.process.pid, try ownsTextFocus(field, in: window),
              try uniqueWindowHandles() == windows, try read(.role, of: window) == .window else { return nil }

        var path = [field]
        var child = field
        var remaining = budget.maximumNodes
        while child != window {
          guard remaining > 0, path.count <= budget.maximumDepth, current(), let parent = try parent(of: child),
                !path.contains(parent), try processIdentifier(of: parent) == transition.process.pid,
                try self.window(containing: parent) == window else { return nil }

          let siblings = try transport.readElements(kAXChildrenAttribute, from: handle(for: parent), limit: remaining)
          remaining -= siblings.count
          let childHandle = try handle(for: child)
          guard siblings.filter({ $0 == childHandle }).count == 1 else { return nil }

          if parent == window {
            for sibling in siblings {
              guard ContinuousClock.now < deadline, try read(.role, of: element(sibling)).rawValue != kAXSheetRole else { return nil }
            }
          }
          path.append(parent)
          child = parent
        }
        return try ownsTextFocus(field, in: window) ? path : nil
      }
      guard let path = try ancestry(), try isEmptySearchField(field, in: window, isCurrent: current),
            try ancestry() == path, try isEmptySearchField(field, in: window, isCurrent: current),
            try ancestry() == path, current() else { return false }

      try checkpoint()
      return true
    }

    /// The profile identity must come from an independent mapping, never the menu title.
    public func pendingAddressTransition(from source: TextFocus, profile: UUID) throws -> AddressTransition? {
      guard try matchesSelectionSearch(after: source, menuSucceeded: false),
            let window = try focusedWindow(), try handle(for: window) == source.window,
            try handle(for: focusedElement()) == source.field, try attachedSheets(of: window).isEmpty,
            let before = try uniqueWindowHandles(), before.contains(source.window),
            try uniqueWindowHandles() == before, try matchesSelectionSearch(after: source, menuSucceeded: false),
            try handle(for: focusedElement()) == source.field else { return nil }

      return try AddressTransition(profile: profile, source: windowIdentity(window), field: source.field, windows: before)
    }

    /// Read-only. The provider must independently identify the requested profile's window and address field.
    public func matchesNewAddressField(after transition: AddressTransition, owns: (Element) throws -> Bool,
                                       destination: () throws -> (transition: UUID, profile: UUID, window: Element, field: Element)?) throws -> Bool
    {
      guard transition.source.queue === queue, try handle(for: application) == transition.source.application,
            let expected = try destination(), expected.transition == transition.id, expected.profile == transition.profile,
            let toolbar = try parent(of: expected.field) else { return false }

      func matches() throws -> Bool {
        let window = expected.window, field = expected.field
        let id = try handle(for: window)
        guard try owns(window), try owns(toolbar), try owns(field), try ownsTextFocus(field, in: window),
              try processIdentifier(of: toolbar) == processIdentifier(of: application),
              !transition.windows.contains(id), try uniqueWindowHandles() == transition.windows.union([id]),
              try focusedWindow() == window, try read(.role, of: window) == .window,
              try attachedSheets(of: window).isEmpty, try handle(for: field) != transition.field,
              try isEmptySearchField(field, in: window),
              try parent(of: field) == toolbar, try read(.role, of: toolbar).rawValue == kAXToolbarRole,
              try parent(of: toolbar) == window, try self.window(containing: toolbar) == window,
              try children(of: window).filter({ $0 == toolbar }).count == 1,
              try children(of: toolbar).filter({ $0 == field }).count == 1 else { return false }

        return try ownsTextFocus(field, in: window) && processIdentifier(of: toolbar) == processIdentifier(of: application)
      }
      guard try matches(), let current = try destination(), current == expected else { return false }

      return try matches()
    }

    private func ownsSearchField(_ field: Element, in window: Element) throws -> Bool {
      try focusedElementInApplication() == field && self.window(containing: field) == window && read(.role, of: field) == .textField &&
        read(.subrole, of: field) == kAXSearchFieldSubrole && read(.enabled, of: field) &&
        ownsTextFocus(field, in: window)
    }

    private func isEmptySearchField(_ field: Element, in window: Element, isCurrent: () -> Bool = { true }) throws -> Bool {
      try isCurrent() && ownsSearchField(field, in: window) && isSettable(.selectedText, of: field) && isCurrent() &&
        read(.textValue, of: field).isEmpty && ownsSearchField(field, in: window) && isSettable(.selectedText, of: field) && isCurrent()
    }

    public func newEmptySearchField(after previous: TextFocus, expectedField: Element? = nil,
                                    isCurrent: () -> Bool = { true }) throws -> (field: Element, focus: TextFocus)? {
      guard previous.queue === queue, try handle(for: application) == previous.application,
            let window = try focusedWindow(), try handle(for: window) == previous.window,
            let field = try focusedElementInApplication(), expectedField == nil || field == expectedField,
            try handle(for: field) != previous.field,
            try isEmptySearchField(field, in: window, isCurrent: isCurrent) else { return nil }

      return try (field, TextFocus(queue: queue, application: previous.application, field: handle(for: field), window: previous.window))
    }

    public func matchesSearchValue(_ value: String, focus: TextFocus, isCurrent: () -> Bool = { true }) throws -> Bool {
      guard let window = try focusedWindow(), try matchesTextFocus(focus, in: window),
            let field = try focusedElementInApplication(), try handle(for: field) == focus.field,
            try ownsSearchField(field, in: window), isCurrent(),
            try read(.textValue, of: field).utf8.elementsEqual(value.utf8) else { return false }

      return try ownsSearchField(field, in: window) && isCurrent()
    }

    public func matchesSelectionSearch(after source: TextFocus, menuSucceeded: Bool, isCurrent: () -> Bool = { true }) throws -> Bool {
      guard source.queue === queue, try handle(for: application) == source.application,
            let selection = source.selection, let window = try focusedWindow(),
            try handle(for: window) == source.window,
            let current = try textFocus(in: window, capturingSelection: !menuSucceeded, matching: source, isCurrent: isCurrent) else { return false }

      if !menuSucceeded {
        return current.field == source.field && current.selectionRange == source.selectionRange && current.selection?.utf8.elementsEqual(selection.utf8) == true
      }
      return try current.field != source.field && matchesSearchValue(selection, focus: current, isCurrent: isCurrent)
    }

    /// Keep the selection out of workflow variables, notifications and pasteboard fallback.
    public func transferSelectionToSearch(after previous: TextFocus, isCurrent: () -> Bool) throws -> TextFocus? {
      guard let selection = previous.selection else { return nil }

      return try writeSearchText(selection, after: previous, isCurrent: isCurrent)
    }

    public func writeSearchText(_ text: String, after previous: TextFocus, isCurrent: () -> Bool) throws -> TextFocus? {
      guard !text.isEmpty, !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains),
            let field = try focusedElementInApplication(), isCurrent(),
            try newEmptySearchField(after: previous, expectedField: field, isCurrent: isCurrent) != nil,
            let (_, focus) = try newEmptySearchField(after: previous, expectedField: field, isCurrent: isCurrent),
            try focusedElement() == field, isCurrent() else { return nil }

      try Task.checkCancellation()
      try write(.selectedText, value: text, to: field)
      guard isCurrent(), try matchesSearchValue(text, focus: focus, isCurrent: isCurrent) else { return nil }

      try Task.checkCancellation()
      return focus
    }

    public func matchesTextFocus(_ focus: TextFocus, in window: Element) throws -> Bool {
      guard focus.queue === queue, try handle(for: application) == focus.application,
            let current = try textFocus(in: window) else { return false }

      return current.field == focus.field && current.window == focus.window
    }

    /// Only inspect the focused selection, never other rows or the window's sidebar.
    public func selectedFileURL(in window: Element) throws -> URL? {
      guard let focus = try focusedElementInApplication(), try self.window(containing: focus) == window else { return nil }

      func selection() throws -> Element? {
        for name in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
          guard let rows = try toleratingMissing(.skipNoValueOrUnsupported, {
            try transport.readElements(name, from: handle(for: focus), limit: 1)
          }) else { continue }
          guard let row = rows.first else { return nil }

          return try element(row)
        }
        return nil
      }

      guard let item = try selection() else { return nil }

      var file: URL?
      _ = try firstElement(under: item, includingRoot: true, missingChildren: .skipNoValueOrUnsupported,
                           budget: .init(maximumNodes: 32, maximumDepth: 5))
      { node in
        guard let url = try toleratingMissing(.skipNoValueOrUnsupported, { try read(.url, of: node) }) else { return .descend }
        guard url.isFileURL, file == nil || file == url else {
          file = nil
          return .match
        }

        file = url
        return .prune
      }
      guard try focusedWindow() == window, try focusedElementInApplication() == focus, try selection() == item else { return nil }

      return file
    }

    public func menuBar() throws -> Element? {
      try relatedElement(kAXMenuBarAttribute, of: application)
    }

    public func parent(of element: Element) throws -> Element? {
      try relatedElement(kAXParentAttribute, of: element)
    }

    private func relatedElement(_ name: String, of source: Element) throws -> Element? {
      let handle = try handle(for: source)
      let value = try toleratingMissing(.skipNoValueOrUnsupported) { try transport.read(name, from: handle) }
      try checkpoint()
      guard let value else { return nil }
      guard case let .element(related) = value else {
        throw Failure(.malformedValue, operation: name)
      }

      return try element(related)
    }

    public func read<Value>(_ attribute: Attribute<Value>, of element: Element) throws -> Value {
      let handle = try handle(for: element)
      let value = try transport.read(attribute.name, from: handle)
      try checkpoint()
      return try attribute.decode(value)
    }

    /// Queries whether the element allows setting the attribute. AX errors are thrown.
    public func isSettable(_ attribute: WritableAttribute<some Any>, of element: Element) throws -> Bool {
      let settable = try transport.isSettable(attribute.name, on: handle(for: element))
      try checkpoint()
      return settable
    }

    func bounds(for range: NSRange, of element: Element) throws -> CGRect {
      let handle = try handle(for: element)
      let bounds = try transport.bounds(for: range, from: handle)
      try checkpoint()
      return bounds
    }

    public func actionNames(on element: Element) throws -> [String] {
      let names = try transport.actionNames(on: handle(for: element))
      try checkpoint()
      return names
    }

    public func perform(_ action: Action, on element: Element) throws {
      let handle = try handle(for: element)
      try transport.perform(action, on: handle)
      try checkpoint()
    }

    public func write(_ attribute: WritableAttribute<Bool>, value: Bool, to element: Element) throws {
      let handle = try handle(for: element)
      try transport.write(attribute.name, value: value, to: handle)
      try checkpoint()
    }

    public func write(_ attribute: WritableAttribute<String>, value: String, to element: Element) throws {
      let handle = try handle(for: element)
      try transport.write(attribute.name, value: value, to: handle)
      try checkpoint()
    }

    /// Report the AX acknowledgment before testing cancellation at the next
    /// operation, so frame writes can distinguish which steps completed.
    func transportWrite(_ name: String, position: CGPoint, to element: Element) throws {
      try transport.write(name, value: position, to: handle(for: element))
    }

    func transportWrite(_ name: String, size: CGSize, to element: Element) throws {
      try transport.write(name, value: size, to: handle(for: element))
    }

    /// Depth-first pre-order, retaining source child order. Matched roles prune
    /// their descendants even when the requested value is missing (legacy policy).
    /// Missing role and leaf children may be skipped only under the skip policy.
    /// Budget exhaustion is an error, never a successful no-match result.
    public func firstValue<Value>(
      of attribute: Attribute<Value>, atRole role: Role, under root: Element,
      includingRoot: Bool, missingValue: MissingValuePolicy,
      budget: TraversalBudget = .init(),
    ) throws -> Value? {
      try traverse(under: root, includingRoot: includingRoot, missingValue: missingValue, budget: budget) { node, _ in
        let nodeRole = try toleratingMissing(missingValue) { try read(.role, of: node) }
        try checkpoint()
        guard nodeRole == role else { return .descend }

        if let value = try toleratingMissing(missingValue, { try read(attribute, of: node) }) {
          return .match(value)
        }
        return .prune
      }
    }

    /// Searches in depth-first pre-order. The caller owns matching and pruning
    /// policy; the session enforces the traversal budget and element lifetime.
    public func firstElement(
      under root: Element, includingRoot: Bool, missingChildren: MissingValuePolicy,
      budget: TraversalBudget = .init(),
      visit: (Element) throws -> SearchDecision,
    ) throws -> Element? {
      try traverse(under: root, includingRoot: includingRoot, missingValue: missingChildren, budget: budget) { node, _ in
        switch try visit(node) {
        case .match: .match(node)
        case .descend: .descend
        case .prune: .prune
        }
      }
    }

    public enum SearchDecision {
      case match, descend, prune
    }

    func firstElementWithReadableChildren(
      under root: Element, budget: TraversalBudget, matches: (Element) throws -> Bool,
    ) throws -> Element? {
      try traverse(under: root, includingRoot: true, missingValue: .fail, budget: budget,
                   readChildrenBeforeVisit: .skipUnreadable)
      { node, _ in
        try matches(node) ? .match(node) : .descend
      }
    }

    func firstLeaf(under root: Element, budget: TraversalBudget, matches: (Element) throws -> Bool) throws -> Element? {
      try traverse(under: root, includingRoot: true, missingValue: .fail, budget: budget,
                   readChildrenBeforeVisit: .fail)
      { node, isLeaf in
        try isLeaf && matches(node) ? .match(node) : .descend
      }
    }

    private enum EarlyChildRead {
      case skipUnreadable, fail
    }

    /// Batch the first required attribute with children. Never request AXValue on unrelated roles.
    public func scanLabels(under root: Element, includingRoot: Bool, role: Role?, attribute: Attribute<String>,
                           budget: TraversalBudget, visibleRowsOnly: Bool = false, visit: (Element, String) throws -> Void) throws
    {
      let started = ContinuousClock.now
      var count = 0
      let name = role == nil ? attribute.name : kAXRoleAttribute
      defer {
        let elapsed = started.duration(to: .now)
        let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "UIElement")
        log.info("AX scan: \(count) candidates in \(String(describing: elapsed), privacy: .public)")
      }
      func visibleRows() throws -> [Handle] {
        let handle = try handle(for: root)
        let rows = try transport.readElements(kAXVisibleRowsAttribute, from: handle, limit: budget.maximumNodes)
        try checkpoint()
        let children = try transport.readElements(kAXChildrenAttribute, from: handle, limit: budget.maximumNodes)
        guard Set(rows).isSubset(of: Set(children)), Set(rows).count == rows.count else {
          throw Failure(.invalidElement, operation: kAXVisibleRowsAttribute)
        }

        return rows
      }
      var snapshot: [Handle]?
      var batchSupported = true
      let _: Void? = try traverse(under: root, includingRoot: includingRoot || visibleRowsOnly, missingValue: .skipNoValueOrUnsupported, budget: budget) { node, _ in
        if visibleRowsOnly, node == root {
          guard !includingRoot else { throw Failure(.invalidConfiguration, operation: kAXVisibleRowsAttribute) }

          let rows = try visibleRows()
          snapshot = rows
          return .children(rows)
        }
        count += 1
        let pair: (ReadValue?, [Handle])?
        do {
          pair = batchSupported ? try transport.readWithChildren(name, from: handle(for: node)) : nil
          // A nil result means not implemented. An illegal argument is local to this node.
          batchSupported = pair != nil
        } catch let failure as Failure where failure.rawAXStatus == AXError.illegalArgument.rawValue {
          // A batch can fail as a whole or return a boxed error for either attribute.
          pair = nil
        }
        try checkpoint()
        let next: Visit<Void> = pair.map { .children($0.1) } ?? .descend
        if let role {
          let actual: Role
          if let pair {
            guard let raw = pair.0 else { throw Failure(.noValue, operation: name) }

            actual = try Attribute<Role>.role.decode(raw)
          } else {
            actual = try read(.role, of: node)
          }
          guard actual == role else { return next }
        }
        let label: String? = if role == nil, let pair {
          try pair.0.map(attribute.decode)
        } else {
          try toleratingMissing(.skipNoValueOrUnsupported) { try read(attribute, of: node) }
        }
        if let label { try visit(node, label) }
        return next
      }
      if let snapshot {
        guard try visibleRows() == snapshot else { throw Failure(.invalidElement, operation: kAXVisibleRowsAttribute) }

        try checkpoint()
        guard started.duration(to: .now) < budget.elapsedLimit else { throw Failure(.traversalLimitReached, operation: "traversalDeadline") }
      }
    }

    private enum Visit<Value> {
      case match(Value), descend, prune
      case children([Handle])
    }

    private func traverse<Value>(
      under root: Element, includingRoot: Bool, missingValue: MissingValuePolicy,
      budget: TraversalBudget, readChildrenBeforeVisit: EarlyChildRead? = nil,
      visit: (Element, Bool) throws -> Visit<Value>,
    ) throws -> Value? {
      let rootHandle = try handle(for: root)
      guard budget.maximumNodes > 0, budget.maximumDepth >= 0, budget.elapsedLimit > .zero else {
        throw Failure(.invalidConfiguration, operation: "traversalBudget")
      }

      let deadline = ContinuousClock.now.advanced(by: budget.elapsedLimit)
      let previousDeadline = traversalDeadline
      traversalDeadline = min(previousDeadline ?? deadline, deadline)
      defer { traversalDeadline = previousDeadline }
      var visited: Set<Handle> = []
      var stack: [(remaining: ArraySlice<Handle>, depth: Int)] = [([rootHandle][...], 0)]

      while let (siblings, depth) = stack.popLast() {
        try checkpoint()
        var remaining = siblings
        guard let handle = remaining.popFirst() else { continue }

        if !remaining.isEmpty { stack.append((remaining, depth)) }
        guard visited.insert(handle).inserted else { continue }
        guard visited.count <= budget.maximumNodes else { throw Failure(.traversalLimitReached, operation: "traversalNodes") }
        guard depth <= budget.maximumDepth else { throw Failure(.traversalLimitReached, operation: "traversalDepth") }

        let node = try element(handle)
        var prefetched: [Handle]?
        if let readChildrenBeforeVisit {
          do {
            prefetched = try elementHandles(kAXChildrenAttribute, of: node)
          } catch let failure as Failure
            where readChildrenBeforeVisit == .skipUnreadable
            && failure.kind != .traversalLimitReached && failure.kind != .expiredScope
          {
            try checkpoint()
            continue
          }
        } else {
          prefetched = nil
        }
        if includingRoot || depth > 0 {
          let decision = try visit(node, prefetched?.isEmpty == true)
          try checkpoint()
          switch decision {
          case let .match(value): return value
          case .prune: continue
          case .descend: break
          case let .children(handles): prefetched = handles
          }
        }
        let children = try prefetched ?? toleratingMissing(missingValue) { try elementHandles(kAXChildrenAttribute, of: node) } ?? []
        try checkpoint()
        if !children.isEmpty { stack.append((children[...], depth + 1)) }
      }
      return nil
    }

    private func toleratingMissing<T>(_ policy: MissingValuePolicy, _ operation: () throws -> T) throws -> T? {
      do {
        return try operation()
      } catch let failure as Failure {
        guard policy == .skipNoValueOrUnsupported,
              failure.kind == .noValue || failure.kind == .attributeUnsupported else { throw failure }

        return nil
      }
    }

    private func handle(for element: Element) throws -> Handle {
      try checkpoint()
      guard element.scope == scope, let handle = handles[element.key] else {
        throw Failure(.expiredScope, operation: "element")
      }

      return handle
    }

    private func element(_ handle: Handle) throws -> Element {
      try checkpoint()

      if let key = identities[handle] {
        return Element(key: key, scope: scope)
      }

      try transport.setTimeout(timeout, on: handle)
      try checkpoint()
      let key = UUID()
      identities[handle] = key
      handles[key] = handle
      return Element(key: key, scope: scope)
    }

    private func elements(_ name: String, of parent: Element) throws -> [Element] {
      try elementHandles(name, of: parent).map { try element($0) }
    }

    private func elementHandles(_ name: String, of parent: Element) throws -> [Handle] {
      let handle = try handle(for: parent)
      let value = try transport.read(name, from: handle)

      try checkpoint()

      guard case let .elements(handles) = value else {
        throw Failure(.malformedValue, operation: name)
      }

      return handles
    }
  }
}
