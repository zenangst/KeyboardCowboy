import AppKit
@testable import HostInput
import Testing

@MainActor
@Test func textPasteRestoresAllMaterializedItemsAndTypes() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let first = NSPasteboardItem()
  let second = NSPasteboardItem()
  let rtf = Data("{\\rtf1\\ansi original}".utf8)
  #expect(first.setString("original", forType: .string))
  #expect(first.setData(rtf, forType: .rtf))
  #expect(second.setString("second item", forType: .string))
  board.clearContents()
  try #require(board.writeObjects([first, second]))

  try await HostInput.TextClipboard.withTemporaryText("temporary", on: board) { ownsBoard in
    #expect(ownsBoard())
    #expect(board.string(forType: .string) == "temporary")
  }
  let restored = try #require(board.pasteboardItems)
  try #require(restored.count == 2)
  #expect(restored[0].string(forType: .string) == "original")
  #expect(restored[0].data(forType: .rtf) == rtf)
  #expect(restored[1].string(forType: .string) == "second item")
}

@MainActor
@Test func textPasteDoesNotOverwriteANewerCopy() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("original", forType: .string))

  try await HostInput.TextClipboard.withTemporaryText("temporary", on: board) { ownsBoard in
    #expect(ownsBoard())
    board.clearContents()
    #expect(board.setString("new copy", forType: .string))
    #expect(!ownsBoard())
  }
  #expect(board.string(forType: .string) == "new copy")
}

@MainActor
@Test func textPasteRestoresEmptyBoardAfterCancellation() async {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()

  await #expect(throws: CancellationError.self) {
    try await HostInput.TextClipboard.withTemporaryText("temporary", on: board) { _ in
      throw CancellationError()
    }
  }
  #expect(board.pasteboardItems?.isEmpty ?? true)
}
