import Darwin
import Foundation
@testable import ScriptingFeature
import Testing

private typealias Snapshot = AppleScript.FileSourceSnapshot

@Test @MainActor func `file source snapshot compiles only the captured text after replacement`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "literal $name.scpt")
    let approvedBytes = Data("\u{FEFF}-- cafe\u{301}\r\nreturn 1\r\n".utf8)
    try approvedBytes.write(to: file)
    let snapshot = try Snapshot(at: file.path)
    #expect(snapshot.path == file.path)
    #expect(snapshot.bytes == approvedBytes)
    #expect(Data(snapshot.source.utf8) == approvedBytes)

    try Data("return 2".utf8).write(to: file, options: .atomic)
    #expect(try Snapshot(at: file.path).bytes != approvedBytes)
    let compiled = snapshot.compile { Data($0.utf8) }
    #expect(compiled == approvedBytes)
  }
}

@Test func `file source snapshot expands only the current user home marker`() throws {
  #expect(try Snapshot.literalAbsolutePath("~/literal $name.applescript") == NSHomeDirectory() + "/literal $name.applescript")
  #expect(try Snapshot.literalAbsolutePath("/synthetic/../literal.scpt") == "/synthetic/../literal.scpt")
}

@Test(arguments: ["", "~", "~other/file", "relative.scpt", "/synthetic/example.scpt\u{0}.suffix"])
func `file source snapshot rejects invalid paths`(_ path: String) {
  #expect(throws: Snapshot.ReadError.invalidPath) { try Snapshot(at: path) }
}

@Test func `file source snapshot rejects missing files directories and pipes`() throws {
  try withSnapshotDirectory { directory in
    let missing = directory.appending(path: "missing")
    #expect(throws: Snapshot.ReadError.unreadable(.ENOENT)) { try Snapshot(at: missing.path) }
    #expect(throws: Snapshot.ReadError.notRegularFile) { try Snapshot(at: directory.path) }

    let pipe = directory.appending(path: "pipe")
    try #require(mkfifo(pipe.path, 0o600) == 0)
    #expect(throws: Snapshot.ReadError.notRegularFile) { try Snapshot(at: pipe.path) }
  }
}

@Test func `file source snapshot rejects leaf and intermediate symlinks and Finder aliases`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "source.applescript")
    try Data("return 1".utf8).write(to: file)
    let leaf = directory.appending(path: "link.applescript")
    let parent = directory.appending(path: "directory-link")
    let alias = directory.appending(path: "alias.applescript")
    try FileManager.default.createSymbolicLink(at: leaf, withDestinationURL: file)
    try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: directory)
    try URL.writeBookmarkData(file.bookmarkData(options: .suitableForBookmarkFile), to: alias)

    #expect(throws: Snapshot.ReadError.unreadable(.ELOOP)) { try Snapshot(at: leaf.path) }
    #expect(throws: Snapshot.ReadError.unreadable(.ELOOP)) {
      try Snapshot(at: parent.appending(path: file.lastPathComponent).path)
    }
    #expect(throws: Snapshot.ReadError.finderAlias) { try Snapshot(at: alias.path) }
  }
}

@Test func `file source snapshot reads to its byte limit and rejects one more byte`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "source.applescript")
    var bytes = Data(repeating: 65, count: Snapshot.maximumByteCount)
    try bytes.write(to: file)
    #expect(try Snapshot(at: file.path).bytes == bytes)

    bytes.append(65)
    try bytes.write(to: file)
    #expect(throws: Snapshot.ReadError.sourceTooLarge) { try Snapshot(at: file.path) }
  }
}

@Test(arguments: [Data(), Data(" \t\r\n".utf8), Data([0xC0, 0xAF]), Data("return\u{0}1".utf8)])
func `file source snapshot rejects invalid UTF-8 or nontext source bytes`(_ bytes: Data) throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "invalid.applescript")
    try bytes.write(to: file)
    #expect(throws: Snapshot.ReadError.invalidSource) { try Snapshot(at: file.path) }
  }
}

@Test func `file source snapshot rejects a compiled header regardless of extension`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "compiled.applescript")
    try Data("FasdUAS 1.101.10".utf8).write(to: file)
    #expect(throws: Snapshot.ReadError.unsupportedFormat) { try Snapshot(at: file.path) }
  }
}

private func withSnapshotDirectory(_ body: (URL) throws -> Void) throws {
  let manager = FileManager.default
  // The system temporary directory can be spelled through the /var symlink.
  let path = try #require(realpath(manager.temporaryDirectory.path, nil))
  defer { free(path) }

  let root = URL(filePath: String(cString: path), directoryHint: .isDirectory)
  let directory = root.appending(path: "apple-script-snapshot-\(UUID().uuidString)", directoryHint: .isDirectory)
  try manager.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: directory) }
  try body(directory)
}
