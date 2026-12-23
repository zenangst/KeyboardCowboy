#if PRIVATE_ACCEPTANCE
import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
@MainActor func `private Editor allows rename but not run import or activation`() async throws {
  let manager = FileManager.default
  let source = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
  let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
  let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kc-private-\(token)")
  try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? manager.removeItem(at: root) }
  let file = root.appending(path: "workflows.json")
  let bytes = try Data(contentsOf: URL(filePath: source))
  try bytes.write(to: file, options: .withoutOverwriting)
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  let location = try ConfigurationLocation.privateAcceptance(
    arguments: ["test", "--configuration", file.path], root: root.path,
  )
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  let deadline = ContinuousClock.now + .seconds(30)
  while editor.document == nil, editor.reloadError == nil, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  let group = try #require(editor.configurations.first?.groups.first { !$0.workflows.isEmpty })
  editor.selectGroup(group.id)
  editor.selectWorkflow(try #require(group.workflows.first?.id))
  #expect(!editor.canImportLegacy && !editor.canReviewActivation)
  #expect(editor.workflowRunBlocker?.contains("Private Editor") == true)
  editor.runSelectedWorkflow()
  #expect(!editor.isRunningWorkflow)
  let draft = try #require(editor.renameDraft())
  try await editor.saveRename(draft, name: "Disposable review")
  #expect(editor.selectedWorkflow?.name == "Disposable review")
  let saved = try ConfigurationReader.load(from: file)
  #expect(saved.file?.requiresActivationReview == true)
  #expect(saved.source == editor.document?.source)
  try await verifyOrdinaryChain(editor, file: file)
  try await verifyDisabledGroup(editor, file: file)
  #expect(try Data(contentsOf: URL(filePath: source)) == bytes)
  observer.cancel()
  await observer.value
}

@MainActor private func verifyDisabledGroup(_ editor: EditorConfiguration, file: URL) async throws {
  let group = try #require(editor.configurations.first?.groups.first {
    !$0.isEnabled && $0.rule == nil && $0.userModes == nil && $0.legacyFields == nil
  })
  editor.selectGroup(group.id)
  try await editor.addNextWindowWorkflow()
  #expect(editor.canEditKeyboardShortcut && editor.canEditKeyboardSequence)
  let draft = try #require(editor.renameDraft())
  try await editor.saveKeyboardShortcut(draft, keyCode: 23, modifiers: [.control, .option, .command])
  let reopened = try #require(ConfigurationReader.load(from: file).file)
  #expect(try reopened.workflow(at: draft.address).keyboardActivation?.keyCode == 23)
  #expect(!reopened.keyboardActivations().contains { $0.workflowID == draft.address.workflowID })
  #expect(editor.selectedGroup?.isEnabled == false)
  #expect(reopened.requiresActivationReview)
  let edit = try #require(editor.renameGroupDraft())
  try await editor.saveGroup(
    edit, name: edit.name, icon: (edit.symbol, edit.color), rule: edit.applicationRule, isEnabled: true,
  )
  let enabled = try #require(ConfigurationReader.load(from: file).file)
  #expect(enabled.keyboardActivations().contains { $0.workflowID == draft.address.workflowID })
  #expect(enabled.requiresActivationReview && !editor.canReviewActivation)
}

@MainActor private func verifyOrdinaryChain(_ editor: EditorConfiguration, file: URL) async throws {
  let group = try #require(editor.configurations.first?.groups.first {
    $0.isEnabled && $0.rule == nil && $0.userModes == nil && $0.legacyFields == nil
  })
  editor.selectGroup(group.id)
  try await editor.addNextWindowWorkflow()
  let draft = try #require(editor.renameDraft())
  let sequence = ConfigurationDocument.Workflow.KeyboardSequenceActivation(chords: [
    .init(keyCode: 12, modifiers: [.control, .option, .command]), .init(keyCode: 7, modifiers: []),
  ])
  #expect(editor.keyboardSequenceIssue(draft, sequence: sequence) == nil)
  try await editor.saveKeyboardSequence(draft, sequence: sequence)
  let reopened = try #require(ConfigurationReader.load(from: file).file)
  let route = try #require(reopened.keyboardSequenceActivations().first { $0.workflowID == draft.address.workflowID })
  #expect(route.sequence.chords.map(\.keyCode) == [12, 7])
  #expect(!route.sequence.consumesInput && route.sequence.heldLeader != true)
  #expect(reopened.requiresActivationReview)
}
#endif
