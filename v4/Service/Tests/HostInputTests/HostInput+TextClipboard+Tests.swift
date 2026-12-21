import AppKit
@testable import HostInput
import Testing

@MainActor
@Test func `text paste restores all materialized items and types`() async throws {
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

  try await HostInput.TextClipboard().withTemporaryText("temporary", on: board) { lease in
    #expect(lease.ownsBoard)
    #expect(board.string(forType: .string) == "temporary")
  }
  let restored = try #require(board.pasteboardItems)
  try #require(restored.count == 2)
  #expect(restored[0].string(forType: .string) == "original")
  #expect(restored[0].data(forType: .rtf) == rtf)
  #expect(restored[1].string(forType: .string) == "second item")
}

@MainActor
@Test func `text paste does not overwrite A newer copy`() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("original", forType: .string))

  try await HostInput.TextClipboard().withTemporaryText("temporary", on: board) { lease in
    #expect(lease.ownsBoard)
    board.clearContents()
    #expect(board.setString("new copy", forType: .string))
    #expect(!lease.ownsBoard)
  }
  #expect(board.string(forType: .string) == "new copy")
}

@MainActor
@Test func `text paste restores empty board after cancellation`() async {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()

  await #expect(throws: CancellationError.self) {
    try await HostInput.TextClipboard().withTemporaryText("temporary", on: board) { _ in
      throw CancellationError()
    }
  }
  #expect(board.pasteboardItems?.isEmpty ?? true)
}

@MainActor
@Test func `shutdown restores unposted text before the paste body returns`() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("original", forType: .string))
  let clipboard = HostInput.TextClipboard()

  try await clipboard.withTemporaryText("temporary", on: board) { lease in
    #expect(lease.ownsBoard)
    #expect(clipboard.restoreForShutdown() == nil)
    #expect(!lease.ownsBoard)
    #expect(board.string(forType: .string) == "original")
    board.clearContents()
    #expect(board.setString("new copy", forType: .string))
  }
  #expect(board.string(forType: .string) == "new copy")
  await #expect(throws: CancellationError.self) {
    try await clipboard.withTemporaryText("too late", on: board) { _ in
      Issue.record("Shutdown should prevent new paste leases.")
    }
  }
  #expect(board.string(forType: .string) == "new copy")
}

@MainActor
@Test(arguments: [false, true])
func `shutdown waits for posted paste and rechecks ownership`(copyDuringGrace: Bool) async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("original", forType: .string))
  let clipboard = HostInput.TextClipboard()

  try await clipboard.withTemporaryText("temporary", on: board) { lease in
    let postedAt = ContinuousClock.now
    let deadline = lease.markPastePosted(at: postedAt)
    #expect(deadline == postedAt + .milliseconds(200))
    #expect(clipboard.restoreForShutdown(at: postedAt + .milliseconds(50)) == deadline)
    #expect(clipboard.restoreForShutdown(at: deadline - .milliseconds(1)) == deadline)
    #expect(board.string(forType: .string) == "temporary")
    if copyDuringGrace {
      board.clearContents()
      #expect(board.setString("new copy", forType: .string))
    }
    #expect(clipboard.restoreForShutdown(at: deadline) == nil)
    #expect(!lease.ownsBoard)
    #expect(board.string(forType: .string) == (copyDuringGrace ? "new copy" : "original"))
    let change = board.changeCount
    #expect(clipboard.restoreForShutdown(at: deadline) == nil)
    #expect(board.changeCount == change)
  }
}

@MainActor
@Test func `shutdown does not wait for posted paste after ownership is lost`() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("original", forType: .string))
  let clipboard = HostInput.TextClipboard()

  try await clipboard.withTemporaryText("temporary", on: board) { lease in
    let postedAt = ContinuousClock.now
    _ = lease.markPastePosted(at: postedAt)
    board.clearContents()
    #expect(board.setString("new copy", forType: .string))
    #expect(clipboard.restoreForShutdown(at: postedAt) == nil)
    #expect(board.string(forType: .string) == "new copy")
  }
}
