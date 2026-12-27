@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension MigrationPermissionPreviewTests {
  @Test func `stored but incomplete keyboard family is absent from migration review`() async throws {
    let files = try InlineShellApprovalTests.Fixture()
    let ids = ["1", "2"]
    let legacy = try familyArchive(ids, in: files.home)
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    var file = try #require(imported.document.file)
    try file.importOriginalKeyboardTriggers(in: "group", layout: layout)
    file.requiresActivationReview = false
    let original = try ConfigurationReader.parse(file.encoded())
    try original.source.write(to: files.location.url)
    let publication = try await ConfigurationWriter.NativePublication(upgrading: files.location.url, layout: layout)
    let context = try #require(InlineShellApproval.ReviewContext(document: original, layout: layout))
    #expect(Set(context.routes.keys) == Set(ids))
    let reviews = try ids.map { id in
      try #require(InlineShellApproval.keyboardReview(
        at: files.location, workflow: .init(configurationID: "config", groupID: "group", workflowID: id),
        commandID: "script", context: context,
      ))
    }
    try InlineShellApproval.approve(reviews[0], at: files.location)
    #expect(InlineShellApproval.isApproved(reviews[0], at: files.location))
    let partial = try await MigrationPermissionPreview.prepare(
      original: original, pending: publication.document, at: files.location, layout: layout,
    )
    #expect(partial.rows.isEmpty)
    #expect(!InlineShellApproval.isApproved(reviews[1], at: files.location))

    try InlineShellApproval.approve(reviews[1], at: files.location)
    let complete = try await MigrationPermissionPreview.prepare(
      original: original, pending: publication.document, at: files.location, layout: layout,
    )
    #expect(complete.rows.map(\.id.workflow.workflowID) == ids)
    #expect(complete.rows.allSatisfy { $0.id.kind == .keyboard && $0.original.reservedLeaves.count == 2 })
    #expect(complete.rows.allSatisfy { $0.classification == .equivalent && $0.externalFileURLs.count == 2 })
    try await verifyMissingSibling(in: complete, original: original, at: files.location, layout: layout)
  }

  private func verifyMissingSibling(
    in complete: MigrationPermissionPreview, original: ConfigurationDocument,
    at location: ConfigurationLocation, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws {
    let row = try #require(complete.rows.last)
    let previousPath = try #require(row.projected?.compiledAppleScript?.path)
    let path = URL(filePath: previousPath).deletingLastPathComponent().appending(path: "missing.scpt")
    var file = try #require(try ConfigurationReader.parse(complete.pendingSource).file)
    try file.setAppleScriptFile(at: row.id.workflow, commandID: row.id.commandID, path: path.path)
    try file.editWorkflow(at: row.id.workflow) {
      let script = try #require($0.commands[0].reviewedAppleScriptFile)
      $0.commands[0].keyboardScriptDigest = ConfigurationDocument.CommandRow.scriptDigest(script)
    }
    let pending = try ConfigurationReader.parse(file.encoded())
    let preview = try await MigrationPermissionPreview.prepare(
      original: original, pending: pending, at: location, layout: layout,
    )
    #expect(preview.rows.count == 2)
    #expect(preview.rows.allSatisfy {
      $0.projected == nil && $0.classification == .unavailable(.noProjectedReview) && $0.externalFileURLs.contains(path)
    })
    #expect(preview.externalFileURLs == complete.externalFileURLs.union([path]))
    try await preview.validateRevisions(at: location, layout: layout)
    try Data("FasdUAS replacement".utf8).write(to: path)
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await preview.validateRevisions(at: location, layout: layout)
    }
    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await preview.validate(pending: pending, at: location, layout: layout)
    }
    let refreshed = try await MigrationPermissionPreview.prepare(
      original: original, pending: pending, at: location, layout: layout,
    )
    #expect(refreshed.rows.count == 2 && refreshed.rows.allSatisfy { $0.classification == .changed })
    #expect(refreshed.rows.first { $0.id == row.id }?.projected?.existingReceiptMatches == false)
  }

  private func familyArchive(_ ids: [String], in home: URL) throws -> URL {
    let resolved = try #require(realpath(home.path, nil))
    defer { free(resolved) }
    let path = String(cString: resolved)
    let prefix = #"{"key":"Space","modifiers":["fn"]},{"key":"f"}"#
    let owner = #"""
    {"id":"owner","name":"Folder","commands":[{"openCommand":{"path":"\#(path)","meta":{"id":"folder",\#
    "name":"Folder","enabled":true}}}],"trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix),{"key":"a"}]}}}
    """#
    let leaves = try ids.map { id in
      let file = URL(filePath: path).appending(path: id + ".scpt")
      try Data("FasdUAS fixture \(id)".utf8).write(to: file)
      return #"""
      {"id":"\#(id)","name":"Leaf","execution":"concurrent","commands":[{"scriptCommand":{"kind":\#
      {"appleScript":{"variant":{"regular":{}}}},"source":{"path":{"_0":"\#(file.path)"}},"meta":\#
      {"id":"script","name":"Script","enabled":true}}}],\#
      "trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix),{"key":"j"},{"key":"\#(id)"}]}}}
      """#
    }
    let legacy = home.appending(path: "family.json")
    try Data(#"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Family","workflows":[
      \#(([owner] + leaves).joined(separator: ","))
    ]}]}]
    """#.utf8).write(to: legacy)
    return legacy
  }
}
