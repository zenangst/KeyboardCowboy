import Darwin
import Foundation
import OSAKit
import ScriptingFeature
import Testing

private typealias CompiledSnapshot = AppleScript.CompiledFileSnapshot
private typealias ReadError = AppleScript.FileSourceSnapshot.ReadError

@Test @MainActor func `compiled file snapshot loads only the captured bytes and has no origin`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "original.scpt")
    let approvedBytes = try compiledFixture("return 17", language: "AppleScript")
    try approvedBytes.write(to: file)
    let snapshot = try CompiledSnapshot(at: file.path)
    #expect(snapshot.path == file.path)
    #expect(snapshot.bytes == approvedBytes)

    let replacement = try compiledFixture("return 29", language: "AppleScript")
    try replacement.write(to: file, options: .atomic)
    #expect(try CompiledSnapshot(at: file.path).bytes == replacement)
    #expect(snapshot.load { $0 } == approvedBytes)

    let script = try snapshot.load()
    #expect(script.isCompiled)
    #expect(script.language.name == "AppleScript")
    #expect(script.url == nil)
    #expect(script.source == "return 17")
  }
}

@Test @MainActor func `compiled file snapshot loads run-only data without a file origin`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "run-only.scpt")
    let language = try #require(OSALanguage(forName: "AppleScript"))
    let original = OSAScript(
      source: "return 17",
      from: file,
      languageInstance: language.sharedLanguageInstance(),
      using: [],
    )
    #expect(original.url == file)
    let bytes = try #require(original.compiledData(forType: OSAStorageScriptType, using: .preventGetSource, error: nil))
    try bytes.write(to: file)
    let snapshot = try CompiledSnapshot(at: file.path)
    try FileManager.default.removeItem(at: file)

    let loaded = try snapshot.load()
    #expect(loaded.isCompiled)
    #expect(loaded.url == nil)
  }
}

@Test @MainActor func `compiled file snapshot rejects other formats and malformed AppleScript`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "script.scpt")
    let alternative = try compiledFixture("17;", language: "JavaScript")
    try alternative.write(to: file)
    #expect(throws: ReadError.unsupportedFormat) { try CompiledSnapshot(at: file.path) }
    try Data("return 17".utf8).write(to: file)
    #expect(throws: ReadError.unsupportedFormat) { try CompiledSnapshot(at: file.path) }

    try Data("FasdUAS 1.101.10 corrupt".utf8).write(to: file)
    let malformed = try CompiledSnapshot(at: file.path)
    #expect(throws: CompiledSnapshot.LoadError.invalidCompiledScript) { try malformed.load() }
  }
}

@Test @MainActor func `compiled file snapshot rejects aliases links bundles and resource forks`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "source.scpt")
    let bytes = try compiledFixture("return 17", language: "AppleScript")
    try bytes.write(to: file)

    let link = directory.appending(path: "link.scpt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(throws: ReadError.unreadable(.ELOOP)) { try CompiledSnapshot(at: link.path) }

    let alias = directory.appending(path: "alias.scpt")
    try URL.writeBookmarkData(file.bookmarkData(options: .suitableForBookmarkFile), to: alias)
    #expect(throws: ReadError.finderAlias) { try CompiledSnapshot(at: alias.path) }

    let bundle = directory.appending(path: "source.scptd")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
    #expect(throws: ReadError.unsupportedFormat) { try CompiledSnapshot(at: bundle.path) }

    let status = bytes.withUnsafeBytes {
      setxattr(file.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
    }
    try #require(status == 0)
    #expect(throws: ReadError.unsupportedFormat) { try CompiledSnapshot(at: file.path) }
  }
}

@Test func `compiled file snapshot uses the same byte cap as text`() throws {
  try withSnapshotDirectory { directory in
    let file = directory.appending(path: "large.scpt")
    var bytes = Data("FasdUAS ".utf8)
    bytes.append(Data(repeating: 0, count: AppleScript.FileSourceSnapshot.maximumByteCount + 1 - bytes.count))
    try bytes.write(to: file)
    #expect(throws: ReadError.sourceTooLarge) { try CompiledSnapshot(at: file.path) }
  }
}

@MainActor private func compiledFixture(_ source: String, language name: String) throws -> Data {
  let language = try #require(OSALanguage(forName: name))
  let script = OSAScript(source: source, language: language)
  return try #require(script.compiledData(forType: OSAStorageScriptType, using: [], error: nil))
}
