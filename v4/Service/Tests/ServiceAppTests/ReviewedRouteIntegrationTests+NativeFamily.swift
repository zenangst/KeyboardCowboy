#if DEBUG
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension ReviewedRouteIntegrationTests {
  func rekeyNativeFamily(
    _ imported: ConfigurationDocument, location: ConfigurationLocation,
  ) async throws -> (ConfigurationDocument, [InlineShellApproval.Review]) {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    var file = try #require(imported.file)
    file.migrateNativeCommands(layout: layout)
    file = try file.withholdingIncompleteWorkflows(layout: layout)
    file.requiresActivationReview = false
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w0")
    func reviews(_ document: ConfigurationDocument) throws -> [InlineShellApproval.Review] {
      try (0 ... 1).map { index in
        try #require(InlineShellApproval.keyboardReview(
          in: document, at: location,
          workflow: .init(configurationID: "c", groupID: "g", workflowID: "w\(index)"), commandID: "s\(index)",
        ))
      }
    }
    let before = try ConfigurationReader.parse(file.encoded())
    try before.source.write(to: location.url)
    for review in try reviews(before) { try InlineShellApproval.approve(review, at: location) }
    #expect(InlineShellApproval.approvedKeyboardReviews(in: before, at: location).count == 2)
    let store = InlineShellApproval.keyboardApprovalURL(at: location)
    let grants = try Data(contentsOf: store)
    var chords = try #require(file.workflow(at: address).bindingChords(layout: layout))
    let sibling = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w1")
    let occupied = try #require(file.workflow(at: sibling).bindingChords(layout: layout))
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try file.setBindingChords(at: address, chords: occupied, layout: layout)
    }
    #expect(try file.encoded() == before.source)
    chords[1] = .init(keyCode: 6, modifiers: [])
    try file.setBindingChords(at: address, chords: chords, layout: layout)
    let pending = try ConfigurationReader.parse(file.encoded())
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let saved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try saved.source.write(to: location.url)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: saved, at: location).isEmpty)
    #expect(try Data(contentsOf: store) == grants)
    let updated = try reviews(saved)
    #expect(updated[0].binding?.keys.last?.code == 6)
    #expect(updated[0].reservedLeaves == updated[1].reservedLeaves)
    return (saved, updated)
  }
}
#endif
