import Foundation
import ModifierRemappingFeature
import Testing

private typealias LayerDocument = ModifierRemapping.LayerDocument
private typealias LayerStore = ModifierRemapping.LayerDocumentStore

@Test func `momentary layer saves separately from modifier remaps and rejects stale snapshots`() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }

  let url = LayerStore.defaultURL(homeDirectory: home)
  #expect(url == home.appending(path: ".config/keyboardcowboy/v4/momentary-layer.json"))

  let missing = try LayerStore.load(from: url)
  #expect(missing.document == LayerDocument())
  #expect(!FileManager.default.fileExists(atPath: home.path))

  let remapURL = ModifierRemapping.DocumentStore.defaultURL(homeDirectory: home)
  let remapData = Data(#"{"schemaVersion":1,"mapping":{"isEnabled":true,"modifier":"rightShift","tapKeyCode":53,"holdMilliseconds":175}}"#.utf8)
  try FileManager.default.createDirectory(at: remapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  try remapData.write(to: remapURL)
  #expect(try LayerStore.load(from: url) == missing)

  var document = LayerDocument(mapping: .init(
    isEnabled: true, sourceKeyCode: 39, holdMilliseconds: 200,
    bindings: [.init(sourceKeyCode: 0, targetKeyCode: 123), .init(sourceKeyCode: 1, targetKeyCode: 124)],
  ))
  let saved = try LayerStore.save(document, replacing: missing, at: url)
  #expect(try LayerStore.load(from: url) == saved)
  #expect(saved.document.mapping?.enabledLayer?.holdDuration == .milliseconds(200))
  #expect(saved.document.mapping?.enabledLayer?.bindings == document.mapping?.bindings)
  #expect(throws: (any Error).self) { try LayerStore.save(document, replacing: missing, at: url) }

  document.mapping?.isEnabled = false
  let disabled = try LayerStore.save(document, replacing: saved, at: url)
  #expect(disabled.document.mapping?.isValid == true)
  #expect(disabled.document.mapping?.enabledLayer == nil)
  #expect(throws: (any Error).self) { try LayerStore.save(saved.document, replacing: saved, at: url) }
  #expect(try LayerStore.load(from: url) == disabled)
  #expect(try Data(contentsOf: remapURL) == remapData)
}

@Test(arguments: [
  (#"{"schemaVersion":2}"#, LayerStore.Failure.unsupportedVersion),
  (#"{"schemaVersion":1,"future":true}"#, .unsupportedFields),
  (#"{"schemaVersion":1,"mapping":{"isEnabled":true,"sourceKeyCode":39,"holdMilliseconds":200,"bindings":[{"sourceKeyCode":0,"targetKeyCode":123}],"future":true}}"#, .unsupportedFields),
  (#"{"schemaVersion":1,"mapping":{"isEnabled":true,"sourceKeyCode":39,"holdMilliseconds":200,"bindings":[{"sourceKeyCode":0,"targetKeyCode":123,"future":true}]}}"#, .unsupportedFields),
  (#"{"schemaVersion":1,"mapping":{"isEnabled":false,"sourceKeyCode":39,"holdMilliseconds":200,"bindings":[{"sourceKeyCode":39,"targetKeyCode":123}]}}"#, .invalidMapping),
])
private func `momentary layer load rejects invalid settings without changing the file`(json: String, failure: LayerStore.Failure) throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }

  let url = directory.appending(path: "momentary-layer.json")
  let data = Data(json.utf8)
  try data.write(to: url)
  #expect(throws: failure) { try LayerStore.load(from: url) }
  #expect(try Data(contentsOf: url) == data)
}

@Test func `momentary layer validates before creating a file on explicit save`() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }

  let url = LayerStore.defaultURL(homeDirectory: home)
  let missing = try LayerStore.load(from: url)
  let invalid = LayerDocument(mapping: .init(
    isEnabled: true, sourceKeyCode: 39, holdMilliseconds: 0,
    bindings: [.init(sourceKeyCode: 0, targetKeyCode: 123)],
  ))
  #expect(invalid.mapping?.enabledLayer == nil)
  #expect(throws: LayerStore.Failure.invalidMapping) { try LayerStore.save(invalid, replacing: missing, at: url) }
  #expect(!FileManager.default.fileExists(atPath: home.path))

  let saved = try LayerStore.save(LayerDocument(), replacing: missing, at: url)
  #expect(try LayerStore.load(from: url) == saved)
}
