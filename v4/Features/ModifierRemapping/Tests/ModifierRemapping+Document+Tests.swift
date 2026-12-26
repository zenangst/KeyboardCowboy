import Foundation
import ModifierRemappingFeature
import Testing

private typealias Document = ModifierRemapping.Document
private typealias Store = ModifierRemapping.DocumentStore

@Test func `typing protection defaults off and persists when enabled`() throws {
  #expect(try !Store.parse(Data(#"{"schemaVersion":1}"#.utf8)).typingProtectionEnabled)
  let document = Document(typingProtectionEnabled: true)
  #expect(try Store.parse(JSONEncoder().encode(document)) == document)
}

@Test func `remaps use an independent versioned document and reject invalid mappings`() throws {
  let data = Data(
    #"""
    {"schemaVersion":1,"mapping":{"isEnabled":false,"modifier":"rightOption","tapKeyCode":53,"holdMilliseconds":200}}
    """#
    .utf8,
  )
  let mapping = try #require(Store.parse(data).mapping)
  #expect(mapping.modifier == .rightOption)
  #expect(mapping.isValid && mapping.enabledRule == nil)
  var enabled = mapping
  enabled.isEnabled = true
  #expect(enabled.enabledRule?.holdDuration == .milliseconds(200))
  #expect(enabled.enabledRule?.holdModifier == .rightOption)
  #expect(throws: Store.Failure.unsupportedVersion) {
    try Store.parse(Data(#"{"schemaVersion":2}"#.utf8))
  }
  #expect(throws: Store.Failure.unsupportedFields) {
    try Store.parse(Data(#"{"schemaVersion":1,"configurations":[]}"#.utf8))
  }
  #expect(throws: Store.Failure.invalidMapping) {
    try Store
      .parse(
        Data(
          #"""
          {"schemaVersion":1,"mapping":{"isEnabled":true,"modifier":"rightOption","tapKeyCode":54,\#
          "holdMilliseconds":200}}
          """#
          .utf8,
        ),
      )
  }
}

@Test func `escape source round trips with an explicit hold modifier`() throws {
  let data = Data(
    #"""
    {"schemaVersion":1,"mapping":{"isEnabled":true,"sourceKeyCode":53,"tapKeyCode":53,"holdModifier":"leftControl",\#
    "holdMilliseconds":200}}
    """#
    .utf8,
  )
  let document = try Store.parse(data)
  let mapping = try #require(document.mapping)
  #expect(mapping.source == .escape)
  #expect(mapping.enabledRule?.source == .escape)
  #expect(mapping.enabledRule?.holdModifier == .leftControl)
  #expect(try Store.parse(JSONEncoder().encode(document)) == document)
  #expect(throws: Store.Failure.invalidMapping) {
    try Store
      .parse(
        Data(
          #"{"schemaVersion":1,"mapping":{"isEnabled":true,"sourceKeyCode":53,"tapKeyCode":53,"holdMilliseconds":200}}"#
            .utf8,
        ),
      )
  }
}

@Test func `remap saves create only their own file and reject stale drafts`() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let url = Store.defaultURL(homeDirectory: home)
  #expect(url.lastPathComponent == "modifier-remaps.json")
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let workflows = url.deletingLastPathComponent().appending(path: "workflows.json")
  try Data("workflow revision".utf8).write(to: workflows)

  let empty = try Store.load(from: url)
  #expect(empty.document.mapping == nil)
  #expect(!FileManager.default.fileExists(atPath: url.path))
  var document = Document(mapping: .init(isEnabled: true, modifier: .rightShift, tapKeyCode: 53, holdMilliseconds: 175))
  let saved = try Store.save(document, replacing: empty, at: url)
  #expect(try Store.load(from: url) == saved)
  #expect(throws: (any Error).self) { try Store.save(document, replacing: empty, at: url) }

  document.mapping?.isEnabled = false
  let disabled = try Store.save(document, replacing: saved, at: url)
  #expect(disabled.document.mapping?.enabledRule == nil)
  #expect(throws: (any Error).self) { try Store.save(document, replacing: saved, at: url) }
  #expect(try Store.load(from: url) == disabled)
  #expect(try Data(contentsOf: workflows) == Data("workflow revision".utf8))
}
