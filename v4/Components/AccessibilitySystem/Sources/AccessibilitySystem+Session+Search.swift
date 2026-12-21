import ApplicationServices
import Dispatch
import Foundation
import OSLog

public extension AccessibilitySystem.Session {
  internal func pendingSpotlightCopy(
    from focus: TextFocus,
    currentProcess: () -> SearchTransition.Process?,
    isCurrent: () -> Bool,
    version: () -> SpotlightCopy.Version?,
  ) throws -> SpotlightCopy? {
    guard isCurrent(), let source = currentProcess(), source.pid > 0,
          source.launchDate.timeIntervalSinceReferenceDate.isFinite,
          try processIdentifier(of: application) == source.pid, let selection = focus.selection,
          let before = version(), before.changeCount >= 0, before.changeCount < Int.max,
          try matchesSelectionSearch(after: focus, menuSucceeded: false, isCurrent: isCurrent),
          let after = version(), after == before, let current = currentProcess(), current == source,
          isCurrent() else { return nil }

    return SpotlightCopy(
      source: source,
      expected: .init(board: before.board, changeCount: before.changeCount + 1),
      selection: selection,
    )
  }

  /// Observe the destination process before the command, including a windowless search helper.
  internal func pendingSearchTransition(
    _ command: SearchTransition.Command,
    currentProcess: () -> SearchTransition.Process?,
  ) throws -> SearchTransition? {
    guard let process = currentProcess(), process.pid > 0, process.launchDate.timeIntervalSinceReferenceDate.isFinite,
          try processIdentifier(of: application) == process.pid,
          let windows = try uniqueWindowHandles() else { return nil }

    let field = try focusedElementInApplication()
    guard try uniqueWindowHandles() == windows, try focusedElementInApplication() == field,
          let current = currentProcess(), current == process else { return nil }

    return try SearchTransition(
      command: command,
      process: process,
      queue: queue,
      application: handle(for: application),
      windows: windows,
      field: field.map { try handle(for: $0) },
    )
  }

  /// Read-only. Neither focus nor an empty search field identifies the command that opened it.
  internal func matchesSearchDestination(
    after transition: SearchTransition,
    currentProcess: () -> SearchTransition.Process?,
    isCurrent: () -> Bool,
    destination: () -> SearchTransition.Destination?,
  ) throws -> Bool {
    guard isCurrent(), transition.queue === queue, try handle(for: application) == transition.application,
          let expected = destination(), expected.request == transition.id, expected.command == transition.command,
          expected.process == transition.process else { return false }

    let window = expected.window, field = expected.field
    let budget = AccessibilitySystem.TraversalBudget.controlSearch
    let deadline = ContinuousClock.now + budget.elapsedLimit
    func current() -> Bool {
      guard let process = currentProcess(), process == transition.process,
            let evidence = destination() else { return false }

      return evidence.request == expected.request && evidence.command == expected.command && evidence
        .process == process &&
        evidence.window == window && evidence.field == field && isCurrent() && ContinuousClock.now < deadline
    }
    guard current() else { return false }

    let id = try handle(for: window)
    guard !transition.windows.contains(id), try handle(for: field) != transition.field else { return false }

    let windows = transition.windows.union([id])
    func ancestry() throws -> [AccessibilitySystem.Element]? {
      guard current(), try processIdentifier(of: application) == transition.process.pid, try ownsTextFocus(
              field,
              in: window,
            ),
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
            guard ContinuousClock.now < deadline,
                  try read(.role, of: element(sibling)).rawValue != kAXSheetRole else { return nil }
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
  func pendingAddressTransition(from source: TextFocus, profile: UUID) throws -> AddressTransition? {
    guard try matchesSelectionSearch(after: source, menuSucceeded: false),
          let window = try focusedWindow(), try handle(for: window) == source.window,
          try handle(for: focusedElement()) == source.field, try attachedSheets(of: window).isEmpty,
          let before = try uniqueWindowHandles(), before.contains(source.window),
          try uniqueWindowHandles() == before, try matchesSelectionSearch(after: source, menuSucceeded: false),
          try handle(for: focusedElement()) == source.field else { return nil }

    return try AddressTransition(
      profile: profile,
      source: windowIdentity(window),
      field: source.field,
      windows: before,
    )
  }

  /// Read-only. The provider must independently identify the requested profile's window and address field.
  struct AddressDestination: Equatable {
    let transition: UUID
    let profile: UUID
    let window: AccessibilitySystem.Element
    let field: AccessibilitySystem.Element
  }

  func matchesNewAddressField(
    after transition: AddressTransition,
    owns: (AccessibilitySystem.Element) throws -> Bool,
    destination: () throws -> AddressDestination?,
  ) throws -> Bool {
    guard transition.source.queue === queue, try handle(for: application) == transition.source.application,
          let expected = try destination(), expected.transition == transition.id,
          expected.profile == transition.profile,
          let toolbar = try parent(of: expected.field) else { return false }

    func ownsAddress() throws -> Bool {
      let window = expected.window, field = expected.field
      let id = try handle(for: window)
      guard try owns(window), try owns(toolbar), try owns(field), try ownsTextFocus(field, in: window),
            try processIdentifier(of: toolbar) == processIdentifier(of: application),
            !transition.windows.contains(id), try uniqueWindowHandles() == transition.windows.union([id]),
            try focusedWindow() == window, try read(.role, of: window) == .window,
            try attachedSheets(of: window).isEmpty, try handle(for: field) != transition.field,
            try parent(of: field) == toolbar, try read(.role, of: toolbar).rawValue == kAXToolbarRole,
            try parent(of: toolbar) == window, try self.window(containing: toolbar) == window,
            try children(of: window).filter({ $0 == toolbar }).count == 1,
            try children(of: toolbar).filter({ $0 == field }).count == 1 else { return false }

      return try ownsTextFocus(field, in: window) && processIdentifier(of: toolbar) ==
        processIdentifier(of: application) && destination() == expected
    }
    guard try ownsAddress(), try isEmptySearchField(expected.field, in: expected.window),
          try ownsAddress(), try isEmptySearchField(expected.field, in: expected.window),
          try ownsAddress() else { return false }

    try checkpoint()
    return true
  }

  internal func ownsSearchField(
    _ field: AccessibilitySystem.Element,
    in window: AccessibilitySystem.Element,
  ) throws -> Bool {
    try focusedElementInApplication() == field && self
      .window(containing: field) == window && read(.role, of: field) == .textField &&
      read(.subrole, of: field) == kAXSearchFieldSubrole && read(.enabled, of: field) &&
      ownsTextFocus(field, in: window)
  }

  internal func isEmptySearchField(
    _ field: AccessibilitySystem.Element,
    in window: AccessibilitySystem.Element,
    isCurrent: () -> Bool = { true },
  ) throws -> Bool {
    try isCurrent() && ownsSearchField(field, in: window) && isSettable(.selectedText, of: field) && isCurrent() &&
      read(.textValue, of: field).isEmpty && ownsSearchField(field, in: window) && isSettable(
        .selectedText,
        of: field,
      ) && isCurrent()
  }

  func newEmptySearchField(
    after previous: TextFocus,
    expectedField: AccessibilitySystem.Element? = nil,
    isCurrent: () -> Bool = { true },
  ) throws -> (field: AccessibilitySystem.Element, focus: TextFocus)? {
    guard previous.queue === queue, try handle(for: application) == previous.application,
          let window = try focusedWindow(), try handle(for: window) == previous.window,
          let field = try focusedElementInApplication(), expectedField == nil || field == expectedField,
          try handle(for: field) != previous.field,
          try isEmptySearchField(field, in: window, isCurrent: isCurrent) else { return nil }

    return try (
      field,
      TextFocus(queue: queue, application: previous.application, field: handle(for: field), window: previous.window),
    )
  }

  func matchesSearchValue(_ value: String, focus: TextFocus, isCurrent: () -> Bool = { true }) throws -> Bool {
    guard let window = try focusedWindow(), try matchesTextFocus(focus, in: window),
          let field = try focusedElementInApplication(), try handle(for: field) == focus.field,
          try ownsSearchField(field, in: window), isCurrent(),
          try read(.textValue, of: field).utf8.elementsEqual(value.utf8) else { return false }

    return try ownsSearchField(field, in: window) && isCurrent()
  }

  func matchesSelectionSearch(
    after source: TextFocus,
    menuSucceeded: Bool,
    isCurrent: () -> Bool = { true },
  ) throws -> Bool {
    guard source.queue === queue, try handle(for: application) == source.application,
          let selection = source.selection, let window = try focusedWindow(),
          try handle(for: window) == source.window,
          let current = try textFocus(
            in: window,
            capturingSelection: !menuSucceeded,
            matching: source,
            isCurrent: isCurrent,
          ) else { return false }

    if !menuSucceeded {
      return current.field == source.field && current.selectionRange == source.selectionRange && current.selection?
        .utf8
        .elementsEqual(selection.utf8) == true
    }
    return try current.field != source.field && matchesSearchValue(selection, focus: current, isCurrent: isCurrent)
  }

  /// Keep the selection out of workflow variables, notifications and pasteboard fallback.
  func transferSelectionToSearch(after previous: TextFocus, isCurrent: () -> Bool) throws -> TextFocus? {
    guard let selection = previous.selection else { return nil }

    return try writeSearchText(selection, after: previous, isCurrent: isCurrent)
  }

  func writeSearchText(_ text: String, after previous: TextFocus, isCurrent: () -> Bool) throws -> TextFocus? {
    guard !text.isEmpty,
          !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains),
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

  func matchesTextFocus(_ focus: TextFocus, in window: AccessibilitySystem.Element) throws -> Bool {
    guard focus.queue === queue, try handle(for: application) == focus.application,
          let current = try textFocus(in: window) else { return false }

    return current.field == focus.field && current.window == focus.window
  }

  /// Only inspect the focused selection, never other rows or the window's sidebar.
  func selectedFileURL(in window: AccessibilitySystem.Element) throws -> URL? {
    guard let focus = try focusedElementInApplication(),
          try self.window(containing: focus) == window else { return nil }

    func selection() throws -> AccessibilitySystem.Element? {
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
    _ = try firstElement(
      under: item,
      includingRoot: true,
      missingChildren: .skipNoValueOrUnsupported,
      budget: .init(maximumNodes: 32, maximumDepth: 5),
    ) { node in
      guard let url = try toleratingMissing(.skipNoValueOrUnsupported, { try read(.url, of: node) })
      else { return .descend }
      guard url.isFileURL, file == nil || file == url else {
        file = nil
        return .match
      }

      file = url
      return .prune
    }
    guard try focusedWindow() == window, try focusedElementInApplication() == focus,
          try selection() == item else { return nil }

    return file
  }
}
