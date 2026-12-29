import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

extension ShellReviewDraftTests {
  @Test(arguments: [false, true])
  func `enrolling and downgrading requires an explicit decision in each lane`(keyboard: Bool) async throws {
    try await withEditor(active: true, replaceFocus: true) { editor, location, saved in
      editor.selectWorkflow("focus")
      let revision = try #require(editor.renameDraft())
      let initial = try #require(editor.shellReviewDraft(revision, commandID: "focus"))
      #expect(initial.canFollowEditorEdits(keyboard: keyboard))
      #expect(initial.approvalState(keyboard: keyboard) == .notApproved)

      try editor.setShellApproval(true, for: initial, keyboard: keyboard)
      let ordinary = try #require(editor.shellReviewDraft(revision, commandID: "focus"))
      #expect(ordinary.approvalState(keyboard: keyboard) == .revisionOnly)
      #expect(ordinary.approvalState(keyboard: !keyboard) == .notApproved)

      try editor.setShellApproval(true, for: ordinary, keyboard: keyboard, followsEditorEdits: true)
      let durable = try #require(editor.shellReviewDraft(revision, commandID: "focus"))
      #expect(durable.approvalState(keyboard: keyboard) == .followsEditorEdits)
      #expect(durable.approvalState(keyboard: !keyboard) == .notApproved)
      #expect(try Data(contentsOf: location.url) == saved.source)

      try editor.setShellApproval(true, for: durable, keyboard: keyboard)
      let downgraded = try #require(editor.shellReviewDraft(revision, commandID: "focus"))
      #expect(downgraded.approvalState(keyboard: keyboard) == .revisionOnly)
    }
  }

  @Test func `stale opt-ins are revocable even when activation blocks the keyboard review`() async throws {
    try await withEditor(active: true, replaceFocus: true) { editor, location, saved in
      editor.selectWorkflow("focus")
      let revision = try #require(editor.renameDraft())
      let first = try #require(editor.shellReviewDraft(revision, commandID: "focus"))
      try editor.setShellApproval(true, for: first, followsEditorEdits: true)
      let second = try #require(editor.shellReviewDraft(revision, commandID: "focus"))
      try editor.setShellApproval(true, for: second, keyboard: true, followsEditorEdits: true)

      let pending = try await ConfigurationWriter.prepareEdit(in: saved) { $0.requiresActivationReview = true }
      try pending.document.source.write(to: location.url, options: .atomic)
      let deadline = ContinuousClock.now + .seconds(3)
      while editor.document?.source != pending.document.source, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      let current = try #require(editor.renameDraft())
      #expect(current.snapshot.source == pending.document.source)
      let stale = try #require(editor.shellReviewDraft(current, commandID: "focus"))
      #expect(stale.approvalState(keyboard: false) == .staleOptIn)
      #expect(stale.approvalState(keyboard: true) == .staleOptIn)
      #expect(stale.keyboardReview == nil)
      #expect(!stale.canFollowEditorEdits(keyboard: true))

      try editor.setShellApproval(false, for: stale, keyboard: true)
      let manualOnly = try #require(editor.shellReviewDraft(current, commandID: "focus"))
      #expect(manualOnly.approvalState(keyboard: true) == .notApproved)
      #expect(manualOnly.approvalState(keyboard: false) == .staleOptIn)
      try editor.setShellApproval(false, for: manualOnly)
      #expect(editor.shellReviewDraft(current, commandID: "focus")?.approvalState(keyboard: false) == .notApproved)
    }
  }

  @Test func `executable file review cannot enroll in future script-text trust`() async throws {
    try await withEditor(active: true) { editor, _, _ in
      let revision = try #require(editor.renameDraft())
      try await editor.saveShell(revision, commandID: nil, source: "/fixture/tool", executable: true)
      let row = try #require(editor.selectedWorkflow?.commands.last)
      let current = try #require(editor.renameDraft())
      let path = try #require(editor.shellReviewDraft(current, commandID: row.id))
      #expect(!path.canFollowEditorEdits(keyboard: false))
      #expect(throws: EditorConfiguration.ShellReviewError.unconfirmedChange) {
        try editor.setShellApproval(true, for: path, followsEditorEdits: true)
      }
      try editor.setShellApproval(true, for: path)
      #expect(editor.shellReviewDraft(current, commandID: row.id)?.approvalState(keyboard: false) == .revisionOnly)
    }
  }
}
