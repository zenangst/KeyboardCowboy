import AppKit
import OSLog

extension HostInput {
  @MainActor
  package static func prepareTextClipboardToQuit(reply: @escaping @MainActor () -> Void) -> Bool {
    let clipboard = TextClipboard.shared
    guard let deadline = clipboard.restoreForShutdown() else { return false }

    Task {
      try? await ContinuousClock().sleep(until: deadline, tolerance: .zero)
      clipboard.restoreForShutdown()
      reply()
    }
    return true
  }

  @MainActor
  final class TextClipboard {
    enum Failure: Error { case snapshotUnavailable, ownershipLost, writeFailed }
    static let shared = TextClipboard()
    private static let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "TextClipboard")
    private var active: Lease?
    private var isQuitting = false

    @MainActor
    final class Lease {
      private let board: NSPasteboard
      private let saved: [NSPasteboardItem]
      private var change: Int?
      private(set) var pasteDeadline: ContinuousClock.Instant?
      var ownsBoard: Bool {
        guard let change else { return false }

        return board.changeCount == change
      }

      fileprivate init(board: NSPasteboard, saved: [NSPasteboardItem], change: Int) {
        self.board = board
        self.saved = saved
        self.change = change
      }

      func markPastePosted(at now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant {
        let deadline = now + .milliseconds(200)
        pasteDeadline = deadline
        return deadline
      }

      fileprivate func restore() {
        let shouldRestore = ownsBoard
        change = nil
        guard shouldRestore else { return }

        board.clearContents()
        if !saved.isEmpty, !board.writeObjects(saved) { TextClipboard.log.error("Could not restore the pasteboard.") }
      }
    }

    @discardableResult
    func restoreForShutdown(at now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
      isQuitting = true
      guard let lease = active else { return nil }

      if let deadline = lease.pasteDeadline, now < deadline, lease.ownsBoard { return deadline }

      restore(lease)
      return nil
    }

    private func restore(_ lease: Lease) {
      lease.restore()
      if active === lease { active = nil }
    }

    func withTemporaryText(
      _ text: String, on board: NSPasteboard = .general,
      body: @MainActor (Lease) async throws -> Void,
    ) async throws {
      guard !isQuitting else { throw CancellationError() }

      let initial = board.changeCount
      let items = board.pasteboardItems ?? []
      guard !items.isEmpty || board.types?.isEmpty != false else { throw Failure.snapshotUnavailable }

      let saved = try items.map { item in
        let copy = NSPasteboardItem()
        guard !item.types.isEmpty else { throw Failure.snapshotUnavailable }

        for type in item.types {
          guard let data = item.data(forType: type), copy.setData(data, forType: type)
          else { throw Failure.snapshotUnavailable }
        }
        return copy
      }
      try Task.checkCancellation()
      guard board.changeCount == initial else { throw Failure.ownershipLost }

      let lease = Lease(board: board, saved: saved, change: board.clearContents())
      active = lease
      defer { restore(lease) }
      guard lease.ownsBoard else { throw Failure.ownershipLost }
      guard board.setString(text, forType: .string) else { throw Failure.writeFailed }
      guard lease.ownsBoard else { throw Failure.ownershipLost }

      try await body(lease)
    }
  }
}
