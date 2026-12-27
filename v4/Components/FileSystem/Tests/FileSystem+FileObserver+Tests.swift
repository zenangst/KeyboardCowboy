import Darwin
@testable import FileSystem
import Foundation
import Testing

@Test func `file observer follows creation writes replacement and recreation`() async throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("workflows.json")
  let observer = try FileSystem.FileObserver(at: file)
  defer { observer.cancel() }

  try Data("created".utf8).write(to: file)
  try #require(await nextChange(observer.changes))

  try append(to: file)
  try #require(await nextChange(observer.changes))

  try Data("replacement".utf8).write(to: file, options: .atomic)
  try #require(await nextChange(observer.changes))

  // The observer must see writes to the replacement, not just its rename.
  try append(to: file)
  try #require(await nextChange(observer.changes))

  try FileManager.default.removeItem(at: file)
  try #require(await nextChange(observer.changes))

  try Data("recreated".utf8).write(to: file)
  try #require(await nextChange(observer.changes))
}

@Test func `file observer ignores siblings and finishes on cancel`() async throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("workflows.json")
  try Data("original".utf8).write(to: file)
  let observer = try FileSystem.FileObserver(at: file)
  defer { observer.cancel() }

  try append(to: file)
  try #require(await nextChange(observer.changes))
  try Data().write(to: directory.appendingPathComponent("unrelated.json"), options: .atomic)
  #expect(await !nextChange(observer.changes, timeout: .milliseconds(250)))

  // Use a fresh observer because timing out the previous iterator cancels its stream.
  let cancelled = try FileSystem.FileObserver(at: file)
  cancelled.cancel()
  try append(to: file)
  var iterator = cancelled.changes.makeAsyncIterator()
  #expect(await iterator.next() == nil)
}

@Test func `registration and a vnode event report the same file revision only once`() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("observed.txt")
  try Data("original".utf8).write(to: file)
  var info = stat()
  try #require(stat(file.path, &info) == 0)
  var revision = FileSystem.FileObserver.Revision(info)

  try append(to: file)
  try #require(stat(file.path, &info) == 0)
  let registration = revision.record(info)
  let queuedWrite = revision.record(info)
  #expect(registration)
  #expect(!queuedWrite)

  try Data().write(to: directory.appendingPathComponent("sibling.txt"), options: .atomic)
  try #require(stat(file.path, &info) == 0)
  let sibling = revision.record(info)
  #expect(!sibling)

  try append(to: file)
  try #require(stat(file.path, &info) == 0)
  let laterWrite = revision.record(info)
  #expect(laterWrite)
}

private func temporaryDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  return directory
}

private func append(to url: URL) throws {
  let handle = try FileHandle(forWritingTo: url)
  defer { try? handle.close() }
  try handle.seekToEnd()
  try handle.write(contentsOf: Data("!".utf8))
}

private func nextChange(_ changes: AsyncStream<Void>, timeout: Duration = .seconds(2)) async -> Bool {
  await withTaskGroup(of: Bool.self) { group in
    group.addTask {
      var iterator = changes.makeAsyncIterator()
      return await iterator.next() != nil
    }
    group.addTask {
      try? await Task.sleep(for: timeout)
      return false
    }
    let changed = await group.next() ?? false
    group.cancelAll()
    return changed
  }
}
