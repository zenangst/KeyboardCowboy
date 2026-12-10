import CoreGraphics
import RingBuffer

extension WindowFocus {
  public enum SavedScope: Sendable { case app, space, stage }

  /// Saved focus retains a separate cursor and observed predecessor per scope.
  struct StageRing {
    struct Entry: Hashable, Identifiable {
      let windowID: CGWindowID
      let owner: pid_t
      var id: Self { self }
    }

    private var ring = RingBuffer<Entry>()
    private var current: Entry?
    private var previous: Entry?
    private var pending: Entry?

    mutating func observe(_ focused: Entry, in windows: [SpaceRing.Window], scope: SavedScope = .stage) {
      let counts = Dictionary(grouping: windows, by: \.id)
      let candidates: [SpaceRing.Window] = switch scope {
      case .app: windows.filter { $0.owner == focused.owner && $0.isEligible }
      case .space: windows.filter(\.isEligible).sorted { $0.frame.minY < $1.frame.minY }
      case .stage: windows.filter(\.isStageEligible)
      }
      let entries = candidates.compactMap { window -> Entry? in
        guard counts[window.id]?.count == 1 else { return nil }

        return Entry(windowID: window.id, owner: window.owner)
      }
      ring.update(entries)
      if let previous, !entries.contains(previous) { self.previous = nil }
      guard entries.contains(focused) else {
        current = nil
        previous = nil
        return
      }
      guard current != focused else { return }

      previous = current.flatMap { entries.contains($0) ? $0 : nil }
      current = focused
      if pending == focused {
        ring.setCursor(to: focused)
      } else {
        ring.moveEntryToCursor(focused)
      }
      pending = nil
    }

    mutating func select(_ direction: SpaceRing.Direction) -> CGWindowID? {
      guard let current, ring.currentEntries.count > 1 else { return nil }

      if direction == .previous, let previous {
        pending = previous
      } else {
        ring.setCursor(to: current)
        pending = ring.navigate(direction == .next ? .right : .left, entries: ring.currentEntries)
      }
      return pending?.windowID
    }

    mutating func cancelSelection() { pending = nil }
  }
}

extension WindowFocus.SpaceRing.Window {
  var isStageEligible: Bool { isEligible && frame.width > 300 && frame.height > 200 }
}
