import Carbon
import Foundation
import ModifierRemappingFeature
import Testing
@testable import WorkflowEditor

@MainActor
@Test func `Quote keypad preset starts disabled with the nine physical pairs`() {
  let preset = QuoteKeypadEditor.preset
  #expect(preset.sourceKeyCode == UInt16(kVK_ANSI_Quote))
  #expect(preset.holdMilliseconds == 200)
  #expect(preset.isValid)
  #expect(!preset.isEnabled && preset.enabledLayer == nil)
  #expect(preset.bindings.map(\.sourceKeyCode) == [
    kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C,
  ].map(UInt16.init))
  #expect(preset.bindings.map(\.targetKeyCode) == [
    kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
    kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6,
    kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3,
  ].map(UInt16.init))
}

@MainActor
@Test func `A layer edit saves separately and rejects a stale draft`() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let escapeURL = ModifierRemapping.DocumentStore.defaultURL(homeDirectory: home)
  let layerURL = ModifierRemapping.LayerDocumentStore.defaultURL(homeDirectory: home)
  try FileManager.default.createDirectory(at: layerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  let escape = ModifierRemapping.Document.Mapping(
    isEnabled: true, source: .escape, tapKeyCode: ModifierRemapping.Source.escape.keyCode,
    holdModifier: .leftControl, holdMilliseconds: 125,
  )
  let escapeSnapshot = try ModifierRemapping.DocumentStore.save(
    .init(mapping: escape), replacing: ModifierRemapping.DocumentStore.load(from: escapeURL), at: escapeURL,
  )

  let emptyLayer = try ModifierRemapping.LayerDocumentStore.load(from: layerURL)
  var edited = QuoteKeypadEditor.preset
  edited.bindings[0] = .init(sourceKeyCode: UInt16(kVK_ANSI_R), targetKeyCode: UInt16(kVK_ANSI_Keypad0))
  let snapshot = try ModifierRemapping.LayerDocumentStore.save(.init(mapping: edited), replacing: emptyLayer, at: layerURL)
  #expect(snapshot.document.mapping == edited)
  #expect(throws: (any Error).self) {
    try ModifierRemapping.LayerDocumentStore.save(
      .init(mapping: QuoteKeypadEditor.preset), replacing: emptyLayer, at: layerURL,
    )
  }
  let savedLayer = try ModifierRemapping.LayerDocumentStore.load(from: layerURL)
  #expect(savedLayer.document.mapping == edited)
  #expect(try ModifierRemapping.DocumentStore.load(from: escapeURL) == escapeSnapshot)
}
