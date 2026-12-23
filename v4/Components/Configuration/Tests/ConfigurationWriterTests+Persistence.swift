@testable import Configuration
import Foundation
import Testing

@Test func `save rejects stale bytes and keeps override and V 3 read only`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let legacy = location.url
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("config.json")
  let legacyBytes = Data(writerSource.utf8)
  try legacyBytes.write(to: legacy)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  let snapshot = preview.document
  let rename = try await renamed(snapshot, to: "After")
  let override = try ConfigurationLocation.resolve(in: ["--configuration", legacy.path], homeDirectory: home)

  #expect(throws: ConfigurationWriter.SaveError.readOnlyLocation) {
    try ConfigurationWriter.save(rename, at: override)
  }
  try FileManager.default.createSymbolicLink(at: location.url, withDestinationURL: legacy)
  #expect(throws: ConfigurationWriter.SaveError.readOnlyLocation) {
    try ConfigurationWriter.save(rename, at: location)
  }
  try FileManager.default.removeItem(at: location.url)
  #expect(try Data(contentsOf: legacy) == legacyBytes)

  let external = snapshot.source + Data("\n".utf8)
  try external.write(to: location.url)
  #expect(throws: ConfigurationWriter.SaveError.conflict) {
    try ConfigurationWriter.save(rename, at: location)
  }
  #expect(try Data(contentsOf: location.url) == external)

  try FileManager.default.removeItem(at: location.url)
  try ConfigurationWriter.saveImport(preview, at: location)
  try ConfigurationWriter.save(rename, at: location)
  #expect(try Data(contentsOf: location.url) == rename.document.source)
  #expect(try Data(contentsOf: legacy) == legacyBytes)
}

@Test @MainActor func `local save does not echo but another observer and external edits still update`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let snapshot = try await imported(writerSource)
  let initial = snapshot.source
  try initial.write(to: location.url)
  let rename = try await renamed(snapshot, to: "After")

  let baseline = ConfigurationReader.Baseline()
  var local: [Data] = []
  var remote: [Data] = []
  let editor = Task {
    await ConfigurationReader.observe(from: location.url, baseline: baseline) {
      if case let .snapshot(document) = $0 { local.append(document.source) }
    }
  }
  let service = Task {
    await ConfigurationReader.observe(from: location.url) {
      if case let .snapshot(document) = $0 { remote.append(document.source) }
    }
  }
  defer {
    editor.cancel()
    service.cancel()
  }

  try await waitFor { local.count == 1 && remote.count == 1 }
  try ConfigurationWriter.save(rename, at: location)
  baseline.acceptLocalSave(rename.document)
  try await waitFor { remote.contains(rename.document.source) }

  let external = initial + Data("\n".utf8)
  try external.write(to: location.url, options: .atomic)
  try await waitFor { local.contains(external) && remote.contains(external) }
  #expect(local == [initial, external])
  #expect(remote == [initial, rename.document.source, external])
  editor.cancel()
  service.cancel()
  await editor.value
  await service.value
}

@Test @MainActor func `group only legacy import publishes pending review and refuses repeat import`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let legacy = home.appendingPathComponent("groups.json")
  let original = Data(#"[{"id":"group","name":"Group","workflows":[{"id":"workflow","name":"Example"}]}]"#.utf8)
  try original.write(to: legacy)

  var updates: [ConfigurationReader.Update] = []
  let watch = Task {
    await ConfigurationReader.observe(from: location.url) { updates.append($0) }
  }
  defer { watch.cancel() }
  try await waitFor { !updates.isEmpty }
  guard case let .failure(.missingFile(url)) = updates[0] else {
    Issue.record("Expected the observer to start with a missing destination")
    return
  }

  #expect(url == location.url)

  do {
    let discarded = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    #expect(discarded.document.configurations.first?.groups.first?.id == "group")
  }
  try #require(!FileManager.default.fileExists(atPath: location.url.path))
  #expect(try Data(contentsOf: legacy) == original)

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  try ConfigurationWriter.saveImport(preview, at: location)
  try await waitFor { updates.count >= 2 }
  guard case let .snapshot(document) = updates[1] else {
    Issue.record("Expected the observer to publish the imported snapshot")
    return
  }

  let existing = try Data(contentsOf: location.url)
  #expect(document.source == existing)
  #expect(existing == preview.document.source)
  #expect(document.file?.requiresActivationReview == true)

  #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) {
    try ConfigurationWriter.saveImport(preview, at: location)
  }
  #expect(try Data(contentsOf: location.url) == existing)
  #expect(try Data(contentsOf: legacy) == original)

  watch.cancel()
  await watch.value
}

@Test func `refuses to edit legacy or drop unknown versioned fields`() async throws {
  let legacy = try ConfigurationReader.parse(Data(writerSource.utf8))
  await #expect(throws: ConfigurationWriter.SaveError.importRequired) {
    try await renamed(legacy, to: "After")
  }
  let snapshot = try await imported(writerSource)
  let text = try #require(String(data: snapshot.source, encoding: .utf8))
  let extended = Data(("{\"requiresUpgrade\":true," + text.dropFirst()).utf8)
  let document = try ConfigurationReader.parse(extended)
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await renamed(document, to: "After")
  }
}

@Test(arguments: [
  String.Encoding.utf8, .utf16, .utf16BigEndian, .utf16LittleEndian, .utf32BigEndian, .utf32LittleEndian,
])
func `refuses to rewrite duplicate versioned fields`(encoding: String.Encoding) async throws {
  let snapshot = try await imported(writerSource)
  let text = try #require(String(data: snapshot.source, encoding: .utf8))
  let clean = try ConfigurationReader.parse(#require(text.data(using: encoding)))
  _ = try await renamed(clean, to: "After")

  let duplicate = text
    .replacingOccurrences(of: #""name" : "Before""#, with: #""name" : "Before", "na\u006de" : "Before""#)
  try #require(duplicate != text)
  let document = try ConfigurationReader.parse(#require(duplicate.data(using: encoding)))

  await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
    try await renamed(document, to: "After")
  }
}

@Test func `imports checked in V 3 fixture without touching it`() async throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../../Fixtures/json/designTime.json")
  let original = try Data(contentsOf: fixture)
  let legacy = try ConfigurationReader.parse(original)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  let file = try #require(preview.document.file)
  let groups = file.configurations.flatMap(\.groups)
  let workflows = groups.flatMap(\.workflows)
  #expect(groups.map(\.id) == legacy.configurations.flatMap(\.groups).map(\.id))
  #expect(workflows.map(\.id) == legacy.configurations.flatMap(\.groups).flatMap(\.workflows).map(\.id))
  #expect(workflows.contains { $0.trigger != nil })
  let rows = workflows.flatMap(\.commands)
  #expect(rows.map(\.id) == legacy.configurations.flatMap(\.groups).flatMap(\.workflows).flatMap(\.commands).map(\.id))
  #expect(rows.allSatisfy {
    $0.legacyPayload != nil || $0.editableKeyboardSequence != nil || $0.kind == "inputSourceCommand" ||
      $0.editableMenuBarCommand != nil || $0.editableRunShortcut != nil || $0.editableOpenCommand != nil ||
      $0.editableMouseClick != nil || $0.editableTextInsertion != nil || $0.editableApplicationCommand != nil ||
      $0.editableWindowFocus != nil || $0.editableWindowTiling != nil || $0.editableWindowManagement != nil ||
      $0.editableUserMode != nil || $0.systemAction != nil || $0.nativeShell != nil ||
      $0.editableUIElementButton != nil || $0.editableInlineAppleScript != nil || $0.editableAppleScriptPath != nil
  })
  #expect(file.requiresActivationReview)
  #expect(try Data(contentsOf: fixture) == original)
}

@Test func `failed import does not create the destination or change the source`() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: home) }
  let legacy = home.appendingPathComponent("broken.json")
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  let malformed = Data("{".utf8)
  try malformed.write(to: legacy)
  await #expect(throws: ConfigurationReader.ReadError.self) {
    try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  }
  #expect(try Data(contentsOf: legacy) == malformed)
  #expect(!FileManager.default.fileExists(atPath: location.url.path))

  let original = Data(writerSource.utf8)
  try original.write(to: legacy)
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
  // The destination directory was not prepared. Publishing must fail cleanly.
  #expect(throws: (any Error).self) {
    try ConfigurationWriter.saveImport(preview, at: location)
  }
  #expect(!FileManager.default.fileExists(atPath: location.url.path))
  #expect(try Data(contentsOf: legacy) == original)
}
