import Carbon
import Commands
import Configuration
import Foundation
import HostInput
import KeyboardTriggers
import KeyCodeSystem
import MouseFeature
@testable import ServiceApp

/// Injected observations only. No AX lookup, event posting, or activation path.
enum EditorChangeSimulation {
  struct Line: Equatable {
    var bundleID: String
    var systemFocusedPID: pid_t
    var target: WindowFocusTarget
    var document, revision, editor: UUID
    var range, selection: NSRange
    var frame, bounds, startCaret, endCaret: CGRect
  }

  struct Hit: Equatable {
    var line: Line
    var element: UUID
    var point: CGPoint
  }

  struct Item: Equatable {
    var element: UUID
    var role: Command.UIElement.Role
    var value: String
    var enabled, pressable: Bool
    var position: CGPoint?
  }

  struct Menu: Equatable {
    var generation, click: UUID
    var owner: Hit
    var items: [Item]
  }

  enum Effect: Equatable {
    case click(UUID, Hit)
    case clickText(UUID, Item, CGPoint)
  }

  private static func plan(_ workflow: ConfigurationDocument.Workflow) -> (Mouse.Anchor, [String])? {
    let commands = workflow.commands.filter(\.isEffectivelyEnabled)
    guard workflow.isEnabled, workflow.execution == "serial" || workflow.execution == "concurrent",
          (2 ... 3).contains(commands.count), case let .mouse(mouse) = commands[0].content,
          case let .click(.focused(saved)) = mouse.kind, saved == .leading || saved == .topLeading else { return nil }

    func supported(_ meta: Command.Metadata) -> Bool {
      meta.notification == nil && meta.variableName == nil &&
        (workflow.execution == "concurrent" || (meta.delay ?? 0) == 0)
    }
    guard supported(mouse.meta) else { return nil }

    var values = [String]()
    for row in commands.dropFirst() {
      guard case let .uiElement(action) = row.content, action.role == .staticText, action.isValid,
            action.searchScope == nil,
            supported(action.meta) else { return nil }

      values.append(action.value)
    }

    let anchor: Mouse.Anchor = saved == .leading ? .leading : .topLeading
    return (anchor, values)
  }

  static func simulate(
    _ workflow: ConfigurationDocument.Workflow,
    editor: (line: () -> Line?, hit: (CGPoint) -> Hit?),
    menu: () throws -> Menu?,
    query: (String) throws -> [Item]?,
    perform: (Effect) -> Bool,
  ) rethrows -> Bool {
    guard let (anchor, values) = plan(workflow) else { return false }

    let (line, hit) = editor
    let click = UUID()
    guard !Task.isCancelled, let source = line(), let first = verifiedHit(source, anchor: anchor, hit: hit),
          try menu() == nil, hit(first.point) == first, line() == source, !Task.isCancelled,
          perform(.click(click, first)) else { return false }

    var generation: UUID?
    var clicked = false
    for value in values {
      guard !Task.isCancelled, line() == source else { return false }

      let context = try menu()
      guard validate(context, hit: first, click: click, generation: &generation, after: clicked) else { return false }

      // v3 searches the focused window anew for each label. Only a complete miss can continue.
      func current() throws -> Bool {
        try !Task.isCancelled && menu() == context && line() == source && !Task.isCancelled
      }
      guard try current(), let matches = try query(value), matches.count <= 1, try current(),
            let verified = try query(value), verified == matches, try current() else { return false }

      let owned = (context?.items ?? []).filter { $0.role == .staticText && $0.value.utf8.elementsEqual(value.utf8) }
      guard matches == owned else { return false }
      guard let item = matches.first else { continue }
      guard let context, item.enabled,
            item.value.utf8.elementsEqual(value.utf8), verified[0].value.utf8.elementsEqual(value.utf8),
            let point = item.position, point.x.isFinite, point.y.isFinite else { return false }

      let target = Hit(line: source, element: item.element, point: point)
      guard hit(point) == target, try current(), hit(point) == target, try current(),
            perform(.clickText(context.generation, item, point)), !Task.isCancelled else { return false }

      clicked = true
    }
    return clicked
  }

  private static func validate(
    _ context: Menu?, hit first: Hit, click: UUID, generation: inout UUID?, after clicked: Bool,
  ) -> Bool {
    if let context {
      guard context.owner == first, context.click == click,
            generation == nil || generation == context.generation else { return false }

      generation = context.generation
    } else if !clicked { return false }

    return true
  }

  private static func verifiedHit(_ source: Line, anchor: Mouse.Anchor, hit: (CGPoint) -> Hit?) -> Hit? {
    guard source.bundleID == "com.apple.dt.Xcode",
          source.target.pid > 0, source.target.id != 0, source.systemFocusedPID == source.target.pid,
          source.target.launchDate?.timeIntervalSinceReferenceDate.isFinite == true,
          source.range.location >= 0, source.range.length > 0, source.range.length <= Int.max - source.range.location,
          source.selection.location >= source.range.location, source.selection.location < source.range.upperBound,
          source.selection.length >= 0, source.selection.length <= source.range.upperBound - source.selection.location,
          source.frame.width > 0, source.frame.height > 0,
          [source.frame, source.bounds].allSatisfy({ [$0.minX, $0.maxX, $0.minY, $0.maxY].allSatisfy(\.isFinite) }),
          let frame = try? Mouse.textRangeFrame(
            at: anchor,
            applicationBundleIdentifier: source.bundleID,
            selection: { source.selection },
            bounds: { range in
              if range == source.selection { return source.bounds }
              return range.location == source.selection.location ? source
                .startCaret : source.endCaret
            },
            controlFrame: { source.frame },
          ) else { return nil }

    let point = anchor.point(in: frame)
    guard point.x.isFinite, point.y.isFinite, let first = hit(point), first.point == point,
          first.line == source else { return nil }

    return first
  }

  struct BookmarkState: Equatable {
    var line: Line
    var layout: Data
    var bookmarks: Set<UUID>
    var markersOnLine: [UUID: UUID]
    var panel: Menu?
    var deletionTargets: [UUID: UUID]
  }

  enum BookmarkEffect: Equatable {
    case key(KeyboardTriggers.Signature)
    case click(UUID, Hit)
    case delete(UUID, Item, bookmark: UUID)
  }

  @MainActor static func simulateBookmark(
    _ workflow: ConfigurationDocument.Workflow,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    observe: () -> BookmarkState?,
    hit: (CGPoint) -> Hit?,
    perform: (BookmarkEffect) -> Bool,
  ) -> Bool {
    let commands = workflow.commands.filter(\.isEffectivelyEnabled)
    let tail = Array(commands.suffix(3))
    func plain(_ meta: Command.Metadata) -> Bool { meta.notification == nil && meta.variableName == nil }
    guard workflow.isEnabled, workflow.execution == "concurrent", (3 ... 4).contains(commands.count),
          case let .mouse(mouse) = tail[0].content, case .click(.focused(.trailing)) = mouse.kind, plain(mouse.meta),
          case let .uiElement(button) = tail[1].content, plain(button.meta),
          button.role == .button, button.property == .description, button.value == "trash",
          case let .keyboardSequence(last) = tail[2].content, plain(last.meta),
          let playback = last.layoutPlayback, playback.iterations == 1, playback.keys.count == 1,
          playback.keys[0].expectedKeyCode == nil, !playback.keys[0].modifiers.isEmpty,
          let key = try? HostInput.resolveKeyboardSequence(last, lookup: { layout.keyCode(for: $0.label) }).first,
          var source = observe(), source.layout == layout.fingerprint, source.panel == nil,
          source.deletionTargets.isEmpty,
          source.markersOnLine.count == 1, let (bookmark, marker) = source.markersOnLine.first,
          source.bookmarks.contains(bookmark), let target = verifiedHit(source.line, anchor: .trailing, hit: hit),
          target.element == marker, observe() == source, hit(target.point) == target,
          !Task.isCancelled else { return false }

    if commands.count == 4 {
      guard case let .keyboardSequence(escape) = commands[0].content, plain(escape.meta),
            escape.layoutPlayback == nil, escape.keys == [.init(keyCode: UInt16(kVK_Escape))],
            perform(.key(.init(keyCode: UInt16(kVK_Escape), flags: 0))), observe() == source,
            verifiedHit(source.line, anchor: .trailing, hit: hit) == target else { return false }
    }
    let click = UUID()
    guard observe() == source, hit(target.point) == target, !Task.isCancelled, perform(.click(click, target)),
          let opened = observe(), let panel = opened.panel, panel.click == click,
          panel.owner == target else { return false }

    let matches = panel.items.filter { $0.role == .button && $0.value == button.value }
    guard matches.count == 1, let item = matches.first, item.enabled, item.pressable else { return false }

    source.panel = panel
    source.deletionTargets = [item.element: bookmark]
    guard opened == source, observe() == source, !Task.isCancelled,
          perform(.delete(panel.generation, item, bookmark: bookmark)) else { return false }

    // Disappearance of the panel alone is not evidence of which bookmark was removed.
    source.panel = nil
    source.deletionTargets = [:]
    source.bookmarks.remove(bookmark)
    source.markersOnLine.removeValue(forKey: bookmark)
    guard observe() == source, !Task.isCancelled else { return false }

    return perform(.key(.init(keyCode: key.code, flags: key.flags.rawValue)))
  }
}
