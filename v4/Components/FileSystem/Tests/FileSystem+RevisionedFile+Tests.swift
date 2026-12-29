#if DEBUG
import FileSystem
import Foundation
import os
import Testing

private typealias RevisionedFile = FileSystem.RevisionedFile

@Suite struct RevisionedFileTests {
  let directory: URL
  let source: URL
  let sidecar: URL
  let original = Data("original".utf8)
  let replacement = Data("replacement".utf8)

  init() throws {
    let temporaryDirectory = URL.temporaryDirectory
    let path = temporaryDirectory.path
    let canonical = path.hasPrefix("/var/") ? URL(filePath: "/private" + path) : temporaryDirectory
    let directory = canonical.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try Foundation.FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    self.directory = directory
    source = directory.appending(path: "source")
    sidecar = directory.appending(path: "sidecar")
  }

  @Test func `publishes with matching bytes and expected absence`() throws {
    defer { removeDirectory() }
    let absent = directory.appending(path: "absent")
    try original.write(to: sidecar)

    try RevisionedFile.save(replacement, replacing: nil, at: source, checking: [sidecar: original, absent: nil])

    #expect(try RevisionedFile.read(at: source) == replacement)
    #expect(try RevisionedFile.read(at: sidecar) == original)
    #expect(try RevisionedFile.read(at: absent) == nil)
  }

  @Test(arguments: [(nil, Data()), (Data(), nil), (Data(), Data("changed".utf8))] as [(Data?, Data?)])
  func `preserves the source when sidecar revisions differ`(expected: Data?, actual: Data?) throws {
    defer { removeDirectory() }
    try original.write(to: source)
    try actual?.write(to: sidecar)

    #expect(throws: RevisionedFile.Failure.conflict) {
      try RevisionedFile.save(replacement, replacing: original, at: source, checking: [sidecar: expected])
    }
    #expect(try RevisionedFile.read(at: source) == original)
  }

  @Test func `rejects a sidecar alias of a missing destination`() throws {
    defer { removeDirectory() }
    let alias = directory.appending(path: "SOURCE")

    #expect(throws: RevisionedFile.Failure.conflict) {
      try RevisionedFile.save(replacement, replacing: nil, at: source, checking: [alias: nil])
    }
    #expect(try RevisionedFile.read(at: source) == nil)
  }

  @Test func `rejects a hard link to the destination`() throws {
    defer { removeDirectory() }
    try original.write(to: source)
    try Foundation.FileManager.default.linkItem(at: source, to: sidecar)

    #expect(throws: RevisionedFile.Failure.conflict) {
      try RevisionedFile.save(replacement, replacing: original, at: source, checking: [sidecar: original])
    }
    #expect(try RevisionedFile.read(at: source) == original)
  }

  @Test(arguments: [false, true])
  func `rejects symbolic links in checked paths`(isDirectory: Bool) throws {
    defer { removeDirectory() }
    let target = isDirectory ? directory : source
    try original.write(to: source)
    try Foundation.FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: target)
    let checkedURL = isDirectory ? sidecar.appending(path: "absent") : sidecar

    #expect(throws: RevisionedFile.Failure.readOnly) {
      try RevisionedFile.save(replacement, replacing: original, at: source, checking: [checkedURL: nil])
    }
    #expect(try RevisionedFile.read(at: source) == original)
  }

  @Test func `a competing source save and sidecar update cannot both publish`() throws {
    defer { removeDirectory() }
    try original.write(to: source)
    let results = OSAllocatedUnfairLock(initialState: [Result<Void, any Error>]())

    DispatchQueue.concurrentPerform(iterations: 2) { writer in
      let result = Result {
        if writer == 0 {
          try RevisionedFile.save(replacement, replacing: original, at: source, checking: [sidecar: nil])
        } else {
          try RevisionedFile.update(at: sidecar, checking: original, of: source) { _ in replacement }
        }
      }
      results.withLock { $0.append(result) }
    }

    let failures = results.withLock { results in
      results.compactMap { result -> (any Error)? in
        guard case let .failure(error) = result else { return nil }

        return error
      }
    }
    #expect(failures.count == 1)
    #expect(failures.first as? RevisionedFile.Failure == .conflict)
    let savedSource = try RevisionedFile.read(at: source)
    let savedSidecar = try RevisionedFile.read(at: sidecar)
    #expect(
      (savedSource == replacement && savedSidecar == nil) ||
        (savedSource == original && savedSidecar == replacement),
    )
  }

  private func removeDirectory() {
    try? Foundation.FileManager.default.removeItem(at: directory)
  }
}
#endif
