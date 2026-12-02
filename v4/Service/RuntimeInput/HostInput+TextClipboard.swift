import AppKit
import OSLog

extension HostInput {
  @MainActor
  enum TextClipboard {
    enum Failure: Error { case snapshotUnavailable, ownershipLost, writeFailed }
    private static let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "TextClipboard")

    static func withTemporaryText(
      _ text: String, on board: NSPasteboard = .general,
      body: @MainActor (_ ownsBoard: @MainActor () -> Bool) async throws -> Void,
    ) async throws {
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

      let change = board.clearContents()
      func ownsBoard() -> Bool { board.changeCount == change }
      defer {
        if ownsBoard() {
          board.clearContents()
          if !saved.isEmpty, !board.writeObjects(saved) { Self.log.error("Could not restore the pasteboard.") }
        }
      }
      guard ownsBoard() else { throw Failure.ownershipLost }
      guard board.setString(text, forType: .string) else { throw Failure.writeFailed }

      guard ownsBoard() else { throw Failure.ownershipLost }

      try await body(ownsBoard)
    }
  }
}
