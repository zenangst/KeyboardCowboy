import AccessibilitySystem
import CoreGraphics
import Foundation

public enum Mouse {
  public enum TargetError: Error {
    case noSelectedChild, outsideControl, unverifiedLine
  }

  /// Resolves direct-frame roles, groups, tables, outlines, lists, collections,
  /// scroll areas, web areas, and text-entry areas. Unsupported roles return nil.
  public static func focusedTarget(
    at anchor: Anchor,
    selectedText: String = "",
    applicationBundleIdentifier: String? = nil,
    matching source: AccessibilitySystem.Session.PointerFocus? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> CGPoint? {
    try await accessibility.withFocusedElement(matching: source) { element -> CGPoint? in
      guard let kind = try targetKind(
        role: element.read(.role),
        legacyDescription: { try element.read(.roleDescription) },
      )
      else { return nil }

      if kind == .group, let child = try element.firstChild(where: { child in
        isGroupTarget(
          focused: { try child.read(.focused) },
          selected: { try child.read(.selected) },
        )
      }) {
        return try anchor.point(in: CGRect(
          origin: child.read(.position),
          size: child.read(.size),
        ))
      }
      return try target(
        kind: kind,
        at: anchor, selectedFrame: {
          try selectedFrame(in: element, kind: kind, selectedText: selectedText)
        }, textBounds: {
          try textRangeFrame(
            at: anchor,
            applicationBundleIdentifier: kind == .textRange ? applicationBundleIdentifier : nil,
            selection: { try element.read(.selectedTextRange) },
            bounds: element.bounds,
            controlFrame: {
              try CGRect(origin: element.read(.position), size: element.read(.size))
            },
          )
        }, frame: {
          try CGRect(origin: element.read(.position), size: element.read(.size))
        },
      )
    }
  }

  private static func selectedFrame(
    in element: AccessibilitySystem.FocusedElement, kind: TargetKind, selectedText: String,
  ) throws -> CGRect? {
    let child: AccessibilitySystem.FocusedElement.Child?
    if kind == .list || kind == .collection {
      child = try selectedItem(
        in: element.children(), collection: kind == .collection,
        children: { try $0.children() }, state: (focused: { try $0.read(.focused) },
                                                 selected: { try $0.read(.selected) }), checkpoint: element.checkpoint,
      )
    } else if kind == .scrollArea {
      child = try element.firstInSubtreeWithReadableChildren { node in
        isGroupTarget(focused: { try node.read(.focused) }, selected: { try node.read(.selected) })
      }
    } else if kind == .webArea {
      var selection = HTMLSelection(selectedText)
      child = try element.firstLeaf { leaf in
        selection.matchesLeaf(
          text: { try? leaf.read(.textValue) },
          isFocusedOrSelected: {
            isGroupTarget(focused: { try leaf.read(.focused) }, selected: { try leaf.read(.selected) })
          },
        )
      }
    } else {
      child = try element.firstChild { (try? $0.read(.selected)) == true }
    }
    return try child.map { try CGRect(origin: $0.read(.position), size: $0.read(.size)) }
  }

  enum TargetKind {
    case group, frame, selectedChild, list, collection, scrollArea, webArea, textRange, editor
  }

  static func targetKind(
    role: AccessibilitySystem.Role, legacyDescription: () throws -> String,
  ) rethrows -> TargetKind? {
    switch role {
    case .group: .group
    case .image, .textField: .frame
    case .table, .outline: .selectedChild
    case .list: .list
    case .scrollArea: .scrollArea
    case .webArea: .webArea
    case .textArea: .textRange
    default: try legacyTargetKind(legacyDescription())
    }
  }

  private static func legacyTargetKind(_ description: String) -> TargetKind? {
    // Keep the legacy distinctions until these targets have verified role/subrole mappings.
    switch description {
    case "outline row", "text": .frame
    case "collection": .collection
    case "HTML content": .webArea
    case "editor": .editor
    case "text entry area": .textRange
    default: nil
    }
  }

  static func target(
    kind: TargetKind, at anchor: Anchor,
    selectedFrame: () throws -> CGRect?, textBounds: () throws -> CGRect, frame: () throws -> CGRect,
  ) throws -> CGPoint {
    switch kind {
    case .group, .frame:
      return try anchor.point(in: frame())
    case .textRange, .editor:
      return try anchor.point(in: textBounds())
    case .selectedChild, .list, .collection, .scrollArea, .webArea:
      guard let frame = try selectedFrame() else { throw TargetError.noSelectedChild }

      return anchor.point(in: frame)
    }
  }

  static func isGroupTarget(focused: () throws -> Bool, selected: () throws -> Bool) -> Bool {
    (try? focused()) == true || (try? selected()) == true
  }

  public static func textRangeFrame(
    at anchor: Anchor, applicationBundleIdentifier: String?, selection: () throws -> NSRange,
    bounds: (NSRange) throws -> CGRect, controlFrame: () throws -> CGRect,
  ) throws -> CGRect {
    let range = try selection()
    guard range.location >= 0, range.location != NSNotFound, range.length >= 0,
          range.length <= Int.max - range.location else { throw TargetError.unverifiedLine }

    let rect = try bounds(range)
    guard applicationBundleIdentifier == "com.apple.dt.Xcode",
          [.leading, .topLeading, .trailing].contains(anchor)
    else {
      return try textTargetFrame(
        rect,
        at: anchor,
        applicationBundleIdentifier: applicationBundleIdentifier,
        controlFrame: controlFrame,
      )
    }

    let control = try controlFrame()
    let frame = try textTargetFrame(rect, at: anchor, applicationBundleIdentifier: applicationBundleIdentifier) {
      control
    }
    // The legacy +5 offset can cross a row even when it stays inside the editor.
    let y = anchor.point(in: frame).y
    guard rect.size.height > 0, rect.size.width >= 0, rect.minY < y,
          y < rect.maxY else { throw TargetError.unverifiedLine }

    if range.length > 0 {
      for index in [range.location, range.upperBound] {
        let caret = try bounds(NSRange(location: index, length: 0))
        guard caret.origin.y == rect.origin.y,
              caret.size.height == rect.size.height else { throw TargetError.unverifiedLine }
      }
    }
    guard try selection() == range, try bounds(range) == rect,
          try controlFrame() == control else { throw TargetError.unverifiedLine }

    return frame
  }

  static func textTargetFrame(
    _ bounds: CGRect, at anchor: Anchor, applicationBundleIdentifier: String?, controlFrame: () throws -> CGRect,
  ) throws -> CGRect {
    guard applicationBundleIdentifier == "com.apple.dt.Xcode", anchor != .center else { return bounds }

    let control = try controlFrame()
    let x = anchor == .trailing ? control.maxX - 16 : control.minX + 8
    let frame = CGRect(origin: CGPoint(x: x, y: bounds.minY), size: bounds.size)
    // The trailing anchor adds the selection width and legacy offset, potentially hitting another pane.
    guard control.contains(anchor.point(in: frame)) else { throw TargetError.outsideControl }

    return frame
  }
}
