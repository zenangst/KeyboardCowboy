import Foundation
import ModifierRemappingFeature
import Testing

private typealias LayerDocument = ModifierRemapping.LayerDocument
private typealias LayerStore = ModifierRemapping.LayerDocumentStore

@Test func `momentary layer reads archived bindings independently of modifier remaps`() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }

  let url = LayerStore.defaultURL(homeDirectory: home)
  #expect(url == home.appending(path: ".config/keyboardcowboy/v4/momentary-layer.json"))

  let missing = try LayerStore.load(from: url)
  #expect(missing.document == LayerDocument())
  #expect(!FileManager.default.fileExists(atPath: home.path))

  let remapURL = ModifierRemapping.DocumentStore.defaultURL(homeDirectory: home)
  let remapData = Data(
    #"{"schemaVersion":1,"mapping":{"isEnabled":true,"modifier":"rightShift","tapKeyCode":53,"holdMilliseconds":175}}"#
      .utf8,
  )
  try FileManager.default.createDirectory(at: remapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  try remapData.write(to: remapURL)
  #expect(try LayerStore.load(from: url) == missing)

  var document = LayerDocument(mapping: .init(
    isEnabled: true, sourceKeyCode: 39, holdMilliseconds: 200,
    bindings: [.init(sourceKeyCode: 0, targetKeyCode: 123), .init(sourceKeyCode: 1, targetKeyCode: 124)],
  ))
  try JSONEncoder().encode(document).write(to: url)
  let saved = try LayerStore.load(from: url)
  #expect(saved.document.mapping?.enabledLayer?.holdDuration == .milliseconds(200))
  #expect(saved.document.mapping?.enabledLayer?.bindings == document.mapping?.bindings)

  document.mapping?.isEnabled = false
  try JSONEncoder().encode(document).write(to: url)
  let disabled = try LayerStore.load(from: url)
  #expect(disabled != saved)
  #expect(disabled.document.mapping?.isValid == true)
  #expect(disabled.document.mapping?.enabledLayer == nil)
  #expect(try Data(contentsOf: remapURL) == remapData)
}

@Test(arguments: [
  (#"{"schemaVersion":2}"#, LayerStore.Failure.unsupportedVersion),
  (#"{"schemaVersion":1,"future":true}"#, .unsupportedFields),
  (
    #"""
    {"schemaVersion":1,"mapping":{"isEnabled":true,"sourceKeyCode":39,"holdMilliseconds":200,\#
    "bindings":[{"sourceKeyCode":0,"targetKeyCode":123}],"future":true}}
    """#,
    .unsupportedFields,
  ),
  (
    #"""
    {"schemaVersion":1,"mapping":{"isEnabled":true,"sourceKeyCode":39,"holdMilliseconds":200,\#
    "bindings":[{"sourceKeyCode":0,"targetKeyCode":123,"future":true}]}}
    """#,
    .unsupportedFields,
  ),
  (
    #"""
    {"schemaVersion":1,"mapping":{"isEnabled":false,"sourceKeyCode":39,"holdMilliseconds":200,\#
    "bindings":[{"sourceKeyCode":39,"targetKeyCode":123}]}}
    """#,
    .invalidMapping,
  ),
])
private func `momentary layer load rejects invalid settings without changing the file`(
  json: String,
  failure: LayerStore.Failure,
) throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }

  let url = directory.appending(path: "momentary-layer.json")
  let data = Data(json.utf8)
  try data.write(to: url)
  #expect(throws: failure) { try LayerStore.load(from: url) }
  #expect(try Data(contentsOf: url) == data)
}
