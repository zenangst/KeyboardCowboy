import Configuration
import Foundation
import KeyCodeSystem
import Testing
@testable import WorkflowEditor

@MainActor
struct ShellEditSaveTests {
  @Test(arguments: [false, true], [false, true])
  func `preview and save preserve the selected approval lanes independently`(
    manual: Bool, keyboard: Bool,
  ) async throws {
    try await withEditor { editor, location, commandID in
      let revision = try #require(editor.renameDraft())
      let reviews = try #require(editor.shellReviewDraft(revision, commandID: commandID))
      if manual {
        try InlineShellApproval.setApproval(
          true, for: reviews.review, at: location, expectedStoreRevision: nil, followsEditorEdits: true,
        )
      }
      if keyboard {
        try InlineShellApproval.setApproval(
          true, for: try #require(reviews.keyboardReview), at: location, expectedStoreRevision: nil,
          followsEditorEdits: true,
        )
      }

      let draft = try #require(try editor.beginShellEdit(revision, commandID: commandID))
      let preview = try await editor.previewShellSave(draft, source: "printf updated")
      #expect(preview.renewsManual == manual)
      #expect(preview.renewsKeyboard == keyboard)
      #expect(try ConfigurationReader.read(from: location.url) == revision.snapshot.source)

      try await editor.saveShell(preview, renew: true)
      let saved = try #require(editor.renameDraft())
      let status = try #require(editor.shellReviewDraft(saved, commandID: commandID))
      #expect(status.review.source == "printf updated")
      #expect(status.isManuallyApproved == manual)
      #expect(status.isKeyboardApproved == keyboard)
      #expect(editor.saveApprovalNotice == nil)
    }
  }

  @Test func `repeated source edits rebind the current receipt until the user saves without renewal`() async throws {
    try await withEditor { editor, location, commandID in
      let revision = try #require(editor.renameDraft())
      let review = try #require(editor.shellReviewDraft(revision, commandID: commandID)).review
      try InlineShellApproval.setApproval(
        true, for: review, at: location, expectedStoreRevision: nil, followsEditorEdits: true,
      )

      let unchanged = try #require(try editor.beginShellEdit(revision, commandID: commandID))
      let noOp = try await editor.previewShellSave(unchanged, source: review.source)
      #expect(!noOp.hasChanges)
      try await editor.saveShell(noOp, renew: false)
      #expect(try ConfigurationReader.read(from: location.url) == revision.snapshot.source)
      #expect(InlineShellApproval.isApproved(review, at: location))

      try await editor.saveRename(revision, name: "Renamed")
      let renamed = try #require(editor.renameDraft())
      #expect(editor.shellReviewDraft(renamed, commandID: commandID)?.isManuallyApproved == true)

      for source in ["printf first", "printf second", review.source] {
        let current = try #require(editor.renameDraft())
        let draft = try #require(try editor.beginShellEdit(current, commandID: commandID))
        let preview = try await editor.previewShellSave(draft, source: source)
        #expect(preview.renewsManual)
        try await editor.saveShell(preview, renew: true)
        let saved = try #require(editor.renameDraft())
        #expect(editor.shellReviewDraft(saved, commandID: commandID)?.isManuallyApproved == true)
      }

      let latest = try #require(editor.renameDraft())
      let draft = try #require(try editor.beginShellEdit(latest, commandID: commandID))
      let preview = try await editor.previewShellSave(draft, source: "printf unapproved")
      #expect(preview.renewsManual)
      try await editor.saveShell(preview, renew: false)
      let saved = try #require(editor.renameDraft())
      let status = try #require(editor.shellReviewDraft(saved, commandID: commandID))
      #expect(status.review.source == "printf unapproved")
      #expect(!status.isManuallyApproved)
      #expect(InlineShellApproval.followsEditorEdits(status.review, at: location))
    }
  }

  @Test(arguments: [false, true])
  func `creating the missing keyboard store after opening the editor invalidates either save choice`(
    renew: Bool,
  ) async throws {
    try await withEditor { editor, location, commandID in
      let revision = try #require(editor.renameDraft())
      let initial = try #require(editor.shellReviewDraft(revision, commandID: commandID))
      try InlineShellApproval.setApproval(
        true, for: initial.review, at: location, expectedStoreRevision: nil, followsEditorEdits: true,
      )
      let draft = try #require(try editor.beginShellEdit(revision, commandID: commandID))
      try InlineShellApproval.setApproval(
        true, for: try #require(initial.keyboardReview), at: location, expectedStoreRevision: nil,
        followsEditorEdits: true,
      )

      await #expect(throws: ConfigurationWriter.SaveError.conflict) {
        let preview = try await editor.previewShellSave(draft, source: "printf blocked")
        try await editor.saveShell(preview, renew: renew)
      }
      #expect(try ConfigurationReader.read(from: location.url) == revision.snapshot.source)
      #expect(editor.shellReviewDraft(revision, commandID: commandID)?.isManuallyApproved == true)
      #expect(editor.shellReviewDraft(revision, commandID: commandID)?.isKeyboardApproved == true)
    }
  }

  @Test func `activation saves without reviving either durable script receipt`() async throws {
    try await withEditor { editor, location, commandID in
      let revision = try #require(editor.renameDraft())
      let reviews = try #require(editor.shellReviewDraft(revision, commandID: commandID))
      let keyboard = try #require(reviews.keyboardReview)
      for review in [reviews.review, keyboard] {
        try InlineShellApproval.setApproval(
          true, for: review, at: location, expectedStoreRevision: nil, followsEditorEdits: true,
        )
        try #require(InlineShellApproval.isApproved(review, at: location))
      }
      let stores = try EditorConfiguration.ShellApprovalContext(at: location)

      try await editor.saveRevision(
        revision.snapshot, while: { editor.matches(revision) }, update: { $0.requiresActivationReview = true },
      )
      let activation = try #require(editor.activationDraft())
      try await editor.approveActivation(activation)

      let saved = try #require(editor.renameDraft())
      let status = try #require(editor.shellReviewDraft(saved, commandID: commandID))
      #expect(saved.snapshot.file?.requiresActivationReview == false)
      #expect(try ConfigurationReader.read(from: location.url) == saved.snapshot.source)
      #expect(saved.snapshot.source != revision.snapshot.source)
      #expect(status.context == stores)
      #expect(!status.isManuallyApproved && !status.isKeyboardApproved)
    }
  }

  private func withEditor(
    _ check: (EditorConfiguration, ConfigurationLocation, String) async throws -> Void,
  ) async throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let home = URL(filePath: String(cString: resolved)).appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }

    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let seed = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
    let initial = try shortcutFixture(seed.edit.document.source)
    let edit = try await ConfigurationWriter.prepareEdit(in: initial) { file in
      let row = try #require(try file.workflow(at: seed.address).commands.first)
      try file.removeCommand(row.id, at: seed.address)
      try file.appendInlineShell("printf original", at: seed.address)
      file.requiresActivationReview = false
    }
    let source = edit.document.source
    try source.write(to: location.url)

    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document?.source != source, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    editor.selectWorkflow(seed.address.workflowID)
    let commandID = try #require(editor.selectedWorkflow?.commands.first?.id)
    try await check(editor, location, commandID)

    observer.cancel()
    await observer.value
  }

  private func shortcutFixture(_ bytes: Data) throws -> ConfigurationDocument {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let key = try #require(layout.printableLabel(at: 0))
    var file = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    var configurations = try #require(file["configurations"] as? [[String: Any]])
    var groups = try #require(configurations[0]["groups"] as? [[String: Any]])
    var workflows = try #require(groups[0]["workflows"] as? [[String: Any]])
    workflows[0]["execution"] = "serial"
    let trigger = try JSONSerialization.data(withJSONObject: ["keyboardShortcuts": [
      "allowRepeat": false, "shortcuts": [["key": key, "modifiers": ["@", "fn"]]],
    ]], options: .sortedKeys)
    workflows[0]["trigger"] = try #require(String(bytes: trigger, encoding: .utf8))
    groups[0]["workflows"] = workflows
    configurations[0]["groups"] = groups
    file["configurations"] = configurations
    return try ConfigurationReader.parse(JSONSerialization.data(withJSONObject: file, options: .sortedKeys))
  }
}
