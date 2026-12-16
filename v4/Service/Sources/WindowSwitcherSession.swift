import AppKit

@MainActor
final class WindowSwitcherSession<Element: Equatable & Sendable> {
  struct Item: Equatable, Sendable {
    let target: WindowFocusTarget
    /// A process can reuse a window number during the same launch.
    let element: Element
  }

  private enum State { case idle, loading, picking, confirming, closed }
  private var state = State.idle
  private let enumerate: () async throws -> [Item]
  private let ownsFocus: () -> Bool
  private(set) var items: [Item] = []
  private(set) var index: Int?

  init(enumerate: @escaping () async throws -> [Item], ownsFocus: @escaping () -> Bool) {
    self.enumerate = enumerate
    self.ownsFocus = ownsFocus
  }

  func open() async throws {
    guard state == .idle, !Task.isCancelled, ownsFocus() else { return }

    state = .loading
    defer { if state == .loading { cancel() } }
    let rows = try await enumerate()
    guard state == .loading, !Task.isCancelled, ownsFocus(), !rows.isEmpty,
          rows.allSatisfy({ $0.target.id != 0 && $0.target.pid > 0 && $0.target.launchDate != nil }),
          Set(rows.map(\.target.id)).count == rows.count else { return }

    items = rows
    index = min(1, rows.count - 1)
    state = .picking
  }

  func move(forward: Bool) {
    guard state == .picking, let index else { return }
    guard ownsFocus(), !Task.isCancelled else { return cancel() }

    self.index = (index + (forward ? 1 : items.count - 1)) % items.count
  }

  func cancel() {
    state = .closed
    items = []
    index = nil
  }

  func confirm(activate: (Item) async throws -> Bool, focused: () async throws -> Item?) async throws -> Bool {
    guard state == .picking, let index else { return false }

    let selected = items[index]
    state = .confirming
    defer { cancel() }
    guard !Task.isCancelled, ownsFocus() else { return false }

    let matches = try await enumerate().filter { $0.target.id == selected.target.id }
    guard matches == [selected], state == .confirming, !Task.isCancelled, ownsFocus(),
          try await activate(selected), state == .confirming, !Task.isCancelled else { return false }

    // Successful activation transfers focus away from the picker.
    let actual = try await focused()
    return state == .confirming && !Task.isCancelled && actual == selected
  }
}
