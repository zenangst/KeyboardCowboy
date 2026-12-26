import Configuration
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
      let editableChord = editor.editableKeyboardShortcutChord(layout: layout)
      let chord = try #require(editableChord)
      #expect(editor.canEditKeyboardShortcut && editor.canClearKeyboardShortcut)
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
      #expect(editor.editableKeyboardShortcutChord(layout: layout)?.keyCode == UInt16(newCode))
      #expect(editor.document?.file?.requiresActivationReview == true)
      #expect(try Data(contentsOf: store) == grant)
      #expect(approved.keyboardReview.map { InlineShellApproval.isApproved($0, at: location) } == false)

      let removal = try #require(editor.renameDraft())
      try await editor.clearKeyboardShortcut(removal)
      #expect(!editor.canClearKeyboardShortcut)
      #expect(editor.editableKeyboardShortcutChord(layout: layout) == nil)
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

      try editor.setShellApproval(false, for: first)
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

      let changed = saved.source + Data("\n".utf8)
      try changed.write(to: location.url, options: .atomic)
      #expect(editor.matches(revision))
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(false, for: first)
      }
      let second = try #require(editor.shellReviewDraft(revision, commandID: "second"))
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(true, for: second)
      }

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
