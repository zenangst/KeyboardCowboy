import ApplicationServices
import Dispatch
import Foundation
import OSLog

extension AccessibilitySystem.Session {
  private struct SettingsChoice: Equatable {
    let group: AccessibilitySystem.Element
    let button: AccessibilitySystem.Element
    let active: AccessibilitySystem.Element
  }

  /// The independent provider must throw on uncertainty; nil means confirmed absence. Never retry a partial change.
  func selectSettingsChoice(
    _ request: (description: String, pane: String),
    open: () throws -> Bool,
    settingsWindow: () throws -> AccessibilitySystem.Element?,
    owns: @escaping (AccessibilitySystem.Element) throws -> Bool,
    isCurrent: () -> Bool,
  ) throws -> Bool {
    let (description, title) = request
    guard !title.isEmpty, !description.isEmpty, isCurrent(), let original = try focusedWindow(), try owns(original),
          try attachedSheets(of: original).isEmpty, let before = try uniqueWindowHandles(),
          try before.contains(handle(for: original)), try settingsWindow() == nil,
          try uniqueWindowHandles() == before, try focusedWindow() == original, isCurrent(), try open(),
          isCurrent(), let window = try settingsWindow(),
          try !before.contains(handle(for: window)) else { return false }

    let expected = try before.union([handle(for: window)])
    let identity = try windowIdentity(window)
    guard let close = try verifiedCloseButton(for: identity, owns: owns) else { return false }

    func current() throws -> Bool {
      try isCurrent() && settingsWindow() == window && uniqueWindowHandles() == expected &&
        verifiedCloseButton(for: identity, owns: owns) == close && isCurrent()
    }
    let pane = SettingsPane(session: self, title: title, window: window, close: close, owns: owns)
    guard let initial = try pane.resolve(selected: false, current: current),
          let confirmed = try pane.resolve(selected: false, current: current),
          initial == confirmed, try current() else { return false }

    try perform(.press, on: initial.selector)
    func choice(selected: Bool) throws -> SettingsChoice? {
      try pane.choice(description, selected: selected, initial: initial, current: current)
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

  private struct SettingsPane {
    typealias Element = AccessibilitySystem.Element
    let session: AccessibilitySystem.Session
    let title: String
    let window: Element
    let close: Element
    let owns: (Element) throws -> Bool

    func pressable(_ item: AccessibilitySystem.Element, under parent: AccessibilitySystem.Element) throws -> Bool {
      try owns(item) && session.parent(of: item) == parent && session.window(containing: item) == window &&
        session.read(.enabled, of: item) && session.actionNames(on: item).contains(kAXPressAction)
    }

    func resolve(
      selected: Bool, current: () throws -> Bool,
    ) throws -> (selector: AccessibilitySystem.Element, contents: AccessibilitySystem.Element)? {
      guard try current() else { return nil }

      let children = try session.children(of: window)
      let selectors = try children.filter {
        try session.read(.role, of: $0).rawValue == kAXStaticTextRole && session.read(.textValue, of: $0) == title
      }
      let contents = try session.elements(kAXContentsAttribute, of: window)
      guard selectors.count == 1, let selector = selectors.first, try pressable(selector, under: window),
            try session.read(.selected, of: selector) == selected, contents.count == 1, let group = contents.first,
            children.filter({ $0 == group }).count == 1, try owns(group),
            try session.read(.role, of: group).rawValue == kAXGroupRole,
            try session.parent(of: group) == window, try session.window(containing: group) == window else { return nil }

      return (selector, group)
    }

    func choice(
      _ description: String, selected: Bool, initial: (selector: Element, contents: Element),
      current: () throws -> Bool,
    ) throws -> SettingsChoice? {
      guard let (selector, group) = try resolve(selected: true, current: current), selector == initial.selector,
            group != initial.contents else { return nil }

      let buttons = try session.children(of: group).filter { try session.read(.role, of: $0) == .button }
      let matches = try buttons.filter { try session.read(.accessibilityDescription, of: $0) == description }
      let active = try buttons.filter { try session.read(.selected, of: $0) }
      guard matches.count == 1, let button = matches.first, button != close, try pressable(button, under: group),
            active.count == 1, let currentChoice = active.first, (currentChoice == button) == selected,
            currentChoice != close, try owns(currentChoice), try session.parent(of: currentChoice) == group,
            try session.window(containing: currentChoice) == window else { return nil }

      return SettingsChoice(group: group, button: button, active: currentChoice)
    }
  }

  /// A menu title alone cannot establish which pane owns a button.
  func namedTab(
    _ title: String,
    in window: AccessibilitySystem.Element,
    selected: Bool,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> (AccessibilitySystem.Element, AccessibilitySystem.Element)? {
    guard try focusedWindow() == window, try owns(window), try attachedSheets(of: window).isEmpty else { return nil }

    var matches: [(AccessibilitySystem.Element, AccessibilitySystem.Element)] = []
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

  public func pendingTab(
    _ title: String,
    in window: AccessibilitySystem.Element,
    owns: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> TabTransition? {
    guard let (group, tab) = try namedTab(title, in: window, selected: false, owns: owns) else { return nil }

    let contents = try elements(kAXContentsAttribute, of: group)
    guard contents.count == 1, let pane = contents.first, try owns(pane),
          try parent(of: pane) == group else { return nil }

    return try TabTransition(
      window: windowIdentity(window),
      group: handle(for: group),
      tab: handle(for: tab),
      previousPane: handle(for: pane),
      title: title,
    )
  }

  public func pressTabButton(
    _ title: String,
    after transition: TabTransition,
    owns: (AccessibilitySystem.Element) throws -> Bool,
    isCurrent: () -> Bool,
  ) throws -> Bool {
    func target() throws -> (pane: AccessibilitySystem.Element, button: AccessibilitySystem.Element)? {
      guard isCurrent(), let window = try focusedWindow(), try matchesWindow(transition.window, window),
            let (group, tab) = try namedTab(transition.title, in: window, selected: true, owns: owns),
            try handle(for: group) == transition.group, try handle(for: tab) == transition.tab else { return nil }

      let contents = try elements(kAXContentsAttribute, of: group)
      guard contents.count == 1, let pane = contents.first, try owns(pane), try parent(of: pane) == group,
            try handle(for: pane) != transition.previousPane,
            try read(.role, of: pane).rawValue == kAXGroupRole,
            try self.window(containing: pane) == window else { return nil }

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

  public func raiseWindow(
    _ identity: WindowIdentity,
    matching: (AccessibilitySystem.Element) throws -> Bool,
    isCurrent: () -> Bool,
  ) throws -> Bool {
    let candidates = try windows(limit: 128).filter(matching)
    guard candidates.count == 1, let window = candidates.first,
          try matchesWindow(identity, window), isCurrent() else { return false }

    try perform(.raise, on: window)
    return true
  }

  func ownsTextFocus(_ field: AccessibilitySystem.Element, in window: AccessibilitySystem.Element) throws -> Bool {
    let pid = try processIdentifier(of: application)
    return try processIdentifier(of: window) == pid && processIdentifier(of: field) == pid &&
      focusedWindow() == window && focusedElementInApplication() == field && focusedElement() == field
  }

  public func textFocus(
    in window: AccessibilitySystem.Element,
    capturingSelection: Bool = false,
    isCurrent: () -> Bool = { true },
  ) throws -> TextFocus? {
    try textFocus(in: window, capturingSelection: capturingSelection, matching: nil, isCurrent: isCurrent)
  }

  func textFocus(
    in window: AccessibilitySystem.Element,
    capturingSelection: Bool,
    matching source: TextFocus?,
    isCurrent: () -> Bool,
  ) throws -> TextFocus? {
    guard let field = try focusedElementInApplication(), try self.window(containing: field) == window,
          try [.textField, .textArea].contains(read(.role, of: field)),
          try read(.enabled, of: field) else { return nil }

    let subrole = try toleratingMissing(.skipNoValueOrUnsupported) { try read(.subrole, of: field) }
    guard subrole != kAXSecureTextFieldSubrole else { return nil }

    var focus = try TextFocus(
      queue: queue,
      application: handle(for: application),
      field: handle(for: field),
      window: handle(for: window),
    )
    if capturingSelection {
      func stillOwned() throws -> Bool {
        try matchesTextFocus(focus, in: window) && ownsTextFocus(field, in: window) && isCurrent()
      }
      guard source == nil || source?.field == focus.field, isCurrent(),
            try ownsTextFocus(field, in: window) else { return nil }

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

  func uniqueWindowHandles() throws -> Set<AccessibilitySystem.Handle>? {
    let handles = try windows(limit: 128).map { try handle(for: $0) }
    let unique = Set(handles)
    return unique.count == handles.count ? unique : nil
  }
}
