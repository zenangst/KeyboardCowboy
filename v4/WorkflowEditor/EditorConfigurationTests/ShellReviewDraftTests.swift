import Configuration
import FileSystem
import Foundation
import KeyCodeSystem
import Testing
@testable import WorkflowEditor

@MainActor
struct ShellReviewDraftTests {
  @Test func `shell-only Warp Window East shortcut is editable and has independent grants`() async throws {
    try await withEditor(active: true) { editor, location, _ in
      editor.selectWorkflow("keyboard")
      let workflow = try #require(editor.selectedWorkflow)
      let revision = try #require(editor.renameDraft())
      let approved = try approveKeyboardScript(editor, revision: revision, commandID: "key")
      let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
      #expect(workflow.importedKeyboardRoute == nil)
      let shortcuts = try #require(await editor.shortcutPresentation(layout: layout))
      let chord = try #require(shortcuts.editableChord)
      #expect(shortcuts.canEditShortcut && shortcuts.canClearShortcut)
      #expect(Int(chord.keyCode) == layout.triggerKeyCode(for: "l", matchDisplayValue: false))
      #expect(Set(chord.modifiers) == [.command, .function])
      #expect(LegacyShortcutSummary(workflow: workflow)?.text == "Left Command + Fn + L")
      #expect(DetailSplit.unavailableTriggerExplanation(
        for: workflow, applicationRouteID: nil, hasSavedEditableChord: true,
      ) == nil)

      let store = InlineShellApproval.keyboardApprovalURL(at: location)
      let grant = try Data(contentsOf: store)
      let newCode = try #require(layout.triggerKeyCode(for: "k", matchDisplayValue: false))
      try await editor.saveKeyboardShortcut(revision, keyCode: UInt16(newCode), modifiers: chord.modifiers)
      let updated = try #require(await editor.shortcutPresentation(layout: layout))
      #expect(updated.editableChord?.keyCode == UInt16(newCode))
      #expect(editor.document?.file?.requiresActivationReview == true)
      #expect(try Data(contentsOf: store) == grant)
      #expect(approved.keyboardReview.map { InlineShellApproval.isApproved($0, at: location) } == false)

      let removal = try #require(editor.renameDraft())
      try await editor.clearKeyboardShortcut(removal)
      let cleared = try #require(await editor.shortcutPresentation(layout: layout))
      #expect(!cleared.canClearShortcut)
      #expect(cleared.editableChord == nil)
      #expect(try Data(contentsOf: store) == grant)
    }
  }

  @Test func `new shell on a retained focus shortcut selects keyboard review`() async throws {
    try await withEditor(active: true, replaceFocus: true) { editor, _, _ in
      editor.selectWorkflow("focus")
      let revision = try #require(editor.renameDraft())
      _ = try approveKeyboardScript(editor, revision: revision, commandID: "focus")
    }
  }

  @Test func `add inline shell offers independent keyboard review on an existing app shortcut`() async throws {
    try await withEditor(active: true) { editor, _, _ in
      editor.selectWorkflow("open-app")
      let original = try #require(editor.selectedWorkflow?.importedKeyboardRoute)
      let removal = try #require(editor.renameDraft())
      try await editor.removeCommand(removal, commandID: "app")
      let addition = try #require(editor.renameDraft())
      let source = "printf example"
      try await editor.saveShell(addition, commandID: nil, source: source, executable: false)
      let row = try #require(editor.selectedWorkflow?.commands.first)
      #expect(row.id != "app" && row.legacyPayload == nil)
      #expect(editor.selectedWorkflow?.importedKeyboardRoute == original)
      let pending = try #require(editor.renameDraft())
      #expect(editor.shellReviewDraft(pending, commandID: row.id)?.keyboardReview == nil)

      let activation = try #require(editor.activationDraft())
      try await editor.approveActivation(activation)
      let revision = try #require(editor.renameDraft())
      let approved = try approveKeyboardScript(editor, revision: revision, commandID: row.id)
      #expect(approved.keyboardReview?.source == source)
      #expect(approved.keyboardReview?.binding?.keys == original.keys)
    }
  }

  private func approveKeyboardScript(
    _ editor: EditorConfiguration, revision: EditorConfiguration.RenameDraft, commandID: String,
  ) throws -> EditorConfiguration.ShellReviewDraft {
    let draft = try #require(editor.shellReviewDraft(revision, commandID: commandID))
    #expect(draft.needsReview && draft.keyboardReview != nil && draft.hasManualReview)
    #expect(!draft.isKeyboardApproved && !draft.isManuallyApproved)
    try editor.setShellApproval(true, for: draft, keyboard: true)
    let approved = try #require(editor.shellReviewDraft(revision, commandID: commandID))
    #expect(!approved.needsReview && approved.isKeyboardApproved && !approved.isManuallyApproved)
    return approved
  }

  @Test func `keyboard approval clears the prompt without requiring manual consent`() async throws {
    try await withEditor(active: true) { editor, _, _ in
      editor.selectWorkflow("keyboard")
      let revision = try #require(editor.renameDraft())
      let draft = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect(draft.needsReview && draft.keyboardReview != nil)
      try editor.setShellApproval(true, for: draft, keyboard: true)
      let approved = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect(!approved.needsReview && approved.isKeyboardApproved && !approved.isManuallyApproved)
      try editor.setShellApproval(false, for: approved, keyboard: true)
      #expect(editor.shellReviewDraft(revision, commandID: "key")?.needsReview == true)
    }
  }

  @Test func `saved import shows exact source and consent stays local to the selected row`() async throws {
    try await withEditor { editor, location, saved in
      let revision = try #require(editor.renameDraft())
      let first = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      let second = try #require(editor.shellReviewDraft(revision, commandID: "second"))
      #expect(first.review.source.utf8.elementsEqual("  printf 'é'  \n\n".utf8))
      #expect(editor.canReviewActivation)
      #expect(first.needsReview)
      #expect(InlineShellApproval.approvedSource(for: first.review, at: location) == nil)

      try editor.setShellApproval(true, for: first)
      #expect(editor.shellReviewDraft(revision, commandID: "first")?.needsReview == false)
      #expect(editor.shellReviewDraft(revision, commandID: "second")?.needsReview == true)
      #expect(InlineShellApproval.approvedSource(for: first.review, at: location) != nil)
      #expect(InlineShellApproval.approvedSource(for: second.review, at: location) == nil)
      #expect(editor.canReviewActivation)

      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(false, for: first)
      }
      let refreshed = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      try editor.setShellApproval(false, for: refreshed)
      #expect(editor.shellReviewDraft(revision, commandID: "first")?.needsReview == true)
      #expect(InlineShellApproval.approvedSource(for: first.review, at: location) == nil)
      #expect(try ConfigurationReader.read(from: location.url) == saved.source)
    }
  }

  @Test func `review rejects approve and revoke when disk changed before the observer published`() async throws {
    try await withEditor { editor, location, saved in
      let revision = try #require(editor.renameDraft())
      let first = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      try editor.setShellApproval(true, for: first)
      let approved = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      let second = try #require(editor.shellReviewDraft(revision, commandID: "second"))

      let changed = saved.source + Data("\n".utf8)
      try changed.write(to: location.url, options: .atomic)
      #expect(editor.matches(revision))
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(false, for: approved)
      }
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(true, for: second)
      }
      #expect(editor.shellReviewDraft(revision, commandID: "second") == nil)

      let current = try ConfigurationReader.parse(changed)
      let firstCurrent = try #require(InlineShellApproval.review(
        in: current, at: location, workflow: revision.address, commandID: "first",
      ))
      let secondCurrent = try #require(InlineShellApproval.review(
        in: current, at: location, workflow: revision.address, commandID: "second",
      ))
      #expect(InlineShellApproval.approvedSource(for: firstCurrent, at: location) != nil)
      #expect(InlineShellApproval.approvedSource(for: secondCurrent, at: location) == nil)
    }
  }

  @Test func `an external grant invalidates an open review without changing the workflow`() async throws {
    try await withEditor { editor, location, _ in
      let revision = try #require(editor.renameDraft())
      let draft = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      let invalidation = Task { await editor.waitForShellApprovalChange(draft) }
      defer { invalidation.cancel() }
      try InlineShellApproval.approve(draft.review, at: location)

      #expect(await invalidation.value)
      #expect(editor.detailRevision == draft.detailRevision)
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(false, for: draft)
      }
      #expect(InlineShellApproval.isApproved(draft.review, at: location))
    }
  }

  @Test func `selection and edits invalidate detail work and cancelled lookups return nothing`() async throws {
    try await withEditor { editor, _, _ in
      let original = editor.detailRevision
      editor.selectWorkflow("focus")
      let ordinary = editor.detailRevision
      editor.selectWorkflow("workflow")
      #expect(original != ordinary)
      #expect(editor.detailRevision != original)

      let revision = try #require(editor.renameDraft())
      let beforeEdit = editor.detailRevision
      try await editor.saveRename(revision, name: "Updated workflow")
      #expect(editor.detailRevision != beforeEdit)

      let lookup = Task { await editor.shortcutPresentation(layout: nil) }
      lookup.cancel()
      #expect(await lookup.value == nil)
    }
  }

  private func withEditor(
    active: Bool = false,
    replaceFocus: Bool = false,
    _ check: (EditorConfiguration, ConfigurationLocation, ConfigurationDocument) async throws -> Void,
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let legacy = home.appending(path: "legacy.json")
    try Data(Self.legacyArchive.utf8).write(to: legacy)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    var saved = try ConfigurationWriter.saveImport(imported, at: location, approveAll: active)
    if replaceFocus {
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: "config", groupID: "group", workflowID: "focus",
      )
      let edit = try await ConfigurationWriter.prepareEdit(in: saved) {
        try $0.replaceWindowFocusWithInlineShell("#!/bin/sh\nprintf focus", commandID: "focus", at: address)
      }
      try ConfigurationWriter.save(edit, at: location)
      saved = edit.document
    }
    if active, saved.file?.requiresActivationReview == true {
      let activation = try await ConfigurationWriter.prepareActivationApproval(in: saved)
      try ConfigurationWriter.save(activation, at: location)
      saved = activation.document
    }
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }

    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document?.source != saved.source, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    editor.selectWorkflow("workflow")
    try await check(editor, location, saved)

    observer.cancel()
    await observer.value
  }

  private static let legacyArchive = #"""
  [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Workflow","commands":[
      {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"  printf 'é'  \n\n"}},"meta":{"id":"first",\#
  "name":"First","enabled":true}}},
      {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"  printf 'é'  \n\n"}},"meta":{"id":"second",\#
  "name":"Second","enabled":true}}}
    ]},
    {"id":"keyboard","name":"Warp Window East","execution":"serial","trigger":{"keyboardShortcuts":{
    "allowRepeat":false,"shortcuts":[{"key":"l","modifiers":["@","fn"]}]}},"commands":[
      {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf example"}},
      "meta":{"id":"key","name":"Key","enabled":true}}}
    ]},
    {"id":"focus","name":"Focus","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,
    "shortcuts":[{"key":"h","modifiers":["fn"]}]}},"commands":[
      {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal",
      "meta":{"id":"focus","name":"Focus","enabled":true}}}
    ]},
    {"id":"open-app","name":"Open Terminal","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,
    "shortcuts":[{"key":"j","modifiers":["fn"]}]}},"commands":[
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.Terminal",
      "bundleName":"Terminal","displayName":"Terminal","path":"/System/Applications/Utilities/Terminal.app"},
      "meta":{"id":"app","name":"Open Terminal","enabled":true}}}
    ]}
  ]}]}]
  """#
}

extension ShellReviewDraftTests {
  @Test(arguments: [false, true], [false, true])
  func `stale approve or revoke preserves the newer decision until explicitly retried`(
    approve: Bool, keyboard: Bool,
  ) async throws {
    try await withEditor(active: true) { editor, location, saved in
      editor.selectWorkflow("keyboard")
      let revision = try #require(editor.renameDraft())
      if approve {
        let initial = try #require(editor.shellReviewDraft(revision, commandID: "key"))
        try editor.setShellApproval(true, for: initial, keyboard: keyboard)
      }
      let stale = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      let review = try #require(keyboard ? stale.keyboardReview : stale.review)
      let expectedStore = keyboard ? stale.context.keyboardStore : stale.context.manualStore
      #expect((expectedStore != nil) == approve)

      // Another reviewer saves before this draft reaches the coordinated write.
      try InlineShellApproval.setApproval(!approve, for: review, at: location, expectedStoreRevision: expectedStore)
      #expect(throws: FileSystem.RevisionedFile.Failure.conflict) {
        try InlineShellApproval.setApproval(approve, for: review, at: location, expectedStoreRevision: expectedStore)
      }
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(approve, for: stale, keyboard: keyboard)
      }
      #expect(editor.detailRevision == stale.detailRevision)
      #expect(InlineShellApproval.isApproved(review, at: location) == !approve)

      let refreshed = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      try editor.setShellApproval(approve, for: refreshed, keyboard: keyboard)
      #expect(editor.detailRevision != refreshed.detailRevision)
      #expect(InlineShellApproval.isApproved(review, at: location) == approve)
      let result = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect((keyboard ? result.isManuallyApproved : result.isKeyboardApproved) == false)
      #expect(try Data(contentsOf: location.url) == saved.source)
    }
  }

  @Test func `fresh actions leave an absent store absent and preserve permission in the other store`() async throws {
    try await withEditor(active: true) { editor, location, saved in
      editor.selectWorkflow("keyboard")
      let revision = try #require(editor.renameDraft())
      let initial = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      try editor.setShellApproval(false, for: initial)
      let afterNoOp = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect(afterNoOp.context == initial.context)

      try editor.setShellApproval(true, for: afterNoOp, keyboard: true)
      let runtime = try #require(InlineShellApproval.approvedKeyboardReviews(in: saved, at: location)["keyboard"])
      let manual = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect(manual.isKeyboardApproved && !manual.isManuallyApproved)
      try editor.setShellApproval(true, for: manual)
      #expect(InlineShellApproval.isApproved(runtime, at: location))

      let both = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect(both.isKeyboardApproved && both.isManuallyApproved)
      try editor.setShellApproval(false, for: both, keyboard: true)
      #expect(!InlineShellApproval.isApproved(runtime, at: location))
      let final = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      #expect(!final.isKeyboardApproved && final.isManuallyApproved)
      #expect(try Data(contentsOf: location.url) == saved.source)
    }
  }

  @Test func `the card check reflects separate grants without preparing the permission sheet`() async throws {
    try await withEditor(active: true) { editor, location, _ in
      editor.selectWorkflow("keyboard")
      let revision = try #require(editor.renameDraft())
      @MainActor func status() -> CommandApprovalProbe.Status? {
        CommandApprovalProbe.statuses(
          in: revision.snapshot, at: location, workflow: revision.address, commandIDs: ["key"],
        )["key"]
      }
      #expect(status() == .init(manual: false, keyboard: false))

      _ = try approveKeyboardScript(editor, revision: revision, commandID: "key")
      #expect(status() == .init(manual: false, keyboard: true))

      let review = try #require(editor.shellReviewDraft(revision, commandID: "key"))
      try editor.setShellApproval(true, for: review)
      #expect(status() == .init(manual: true, keyboard: true))
    }
  }
}
