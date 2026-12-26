#if PRIVATE_ACCEPTANCE
import Configuration
import Foundation
import KeyCodeSystem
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
  try await verifyInterpreterEdits(editor, file: file)
  try await verifyBindingEdit(editor, file: file, length: 1)
  try await verifyBindingEdit(editor, file: file, length: 2)
  try await verifyBindingEdit(editor, file: file, length: 1, reviewed: false)
  try await verifyHeldEdit(editor, file: file)
  try await verifyOrdinaryChain(editor, file: file)
  try await verifyDisabledGroup(editor, file: file)
  #expect(try Data(contentsOf: URL(filePath: source)) == bytes)
  observer.cancel()
  await observer.value
}

@MainActor private func verifyInterpreterEdits(_ editor: EditorConfiguration, file: URL) async throws {
  var count = 0
  for group in editor.configurations.flatMap(\.groups) {
    for workflow in group.workflows {
      guard let row = workflow.commands.last, let shell = row.editableShellSource,
            shell.command.shellExecution == .fileInterpreter else { continue }

      editor.selectGroup(group.id)
      editor.selectWorkflow(workflow.id)
      let draft = try #require(editor.renameDraft())
      let source = shell.source + "\n# Disposable edit\n"
      try await editor.saveShell(draft, commandID: row.id, source: source, executable: false)
      let saved = try #require(ConfigurationReader.load(from: file).file)
      let updated = try saved.workflow(at: draft.address)
      let command = try #require(updated.commands.last)
      let identical = command.editableShellSource?.source.utf8.elementsEqual(source.utf8) == true
      #expect(identical && updated.isEnabled == workflow.isEnabled && saved.requiresActivationReview)
      #expect(command.isEnabled == row.isEnabled && (!updated.isEnabled || !command.isEffectivelyEnabled))
      #expect(command.inlineShellRevision == nil && command.editableLiteralInlineShell == nil)
      #expect(updated.importedKeyboardRoute == nil && updated.keyboardBinding == workflow.keyboardBinding)
      count += 1
    }
  }
  #expect(count == 3)
}

@MainActor private func verifyHeldEdit(_ editor: EditorConfiguration, file: URL) async throws {
  let config = try #require(editor.configurations.first)
  let group = try #require(config.groups.first {
    $0.workflows.contains { $0.keyboardSequenceActivation?.heldLeader == true }
  })
  let row = try #require(group.workflows.first { $0.keyboardSequenceActivation?.allowRepeat == true })
  let sequence = try #require(row.keyboardSequenceActivation)
  editor.selectGroup(group.id)
  editor.selectWorkflow(row.id)
  let draft = try #require(editor.renameDraft())
  let shortcuts = try #require(await editor.shortcutPresentation(layout: try? .current()))
  #expect(shortcuts.canEditSequence)
  try await editor.saveKeyboardSequence(draft, sequence: .init(
    chords: [sequence.chords[0], .init(keyCode: 35, modifiers: [])],
    heldLeader: true, minimumHoldMilliseconds: sequence.minimumHoldMilliseconds, allowRepeat: sequence.allowRepeat,
  ))
  let saved = try #require(ConfigurationReader.load(from: file).file)
  let updated = try saved.workflow(at: draft.address)
  #expect(updated.keyboardBinding?.shortcuts.last?.key != row.keyboardBinding?.shortcuts.last?.key)
  #expect(updated.keyboardSequenceActivation?.chords.last?.keyCode == 35)
  #expect(updated.keyboardSequenceActivation?.allowRepeat == true)
  #expect(saved.requiresActivationReview && !editor.matches(draft))
}

@MainActor private func verifyBindingEdit(
  _ editor: EditorConfiguration, file: URL, length: Int, reviewed: Bool = true,
) async throws {
  let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let config = try #require(editor.configurations.first)
  for group in config.groups where group.isEnabled {
    for row in group.workflows {
      guard var chords = row.bindingChords(layout: lookup), chords.count == length, let last = chords.last,
            last.keyCode != 6, reviewed ? row.importedKeyboardRoute?.bundleIdentifier != nil :
            row.importedKeyboardRoute == nil else { continue }

      editor.selectGroup(group.id)
      editor.selectWorkflow(row.id)
      let draft = try #require(editor.renameDraft())
      let shortcuts = try #require(await editor.shortcutPresentation(layout: lookup))
      #expect(shortcuts.canEditShortcut == (length == 1))
      #expect(shortcuts.canEditSequence == (length > 1))
      if reviewed { #expect(editor.keyboardShortcutStatus(for: row) == .pendingReview) }
      chords[length - 1] = .init(keyCode: 6, modifiers: last.modifiers)
      do {
        if length == 1 {
          try await editor.saveKeyboardShortcut(draft, keyCode: 6, modifiers: last.modifiers)
        } else {
          try await editor.saveKeyboardSequence(draft, sequence: .init(chords: chords))
        }
      } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
        continue
      } catch ConfigurationWriter.SaveError.unsupportedKeyboardShortcut {
        continue
      }
      let saved = try #require(ConfigurationReader.load(from: file).file)
      let updated = try saved.workflow(at: draft.address)
      #expect(updated.bindingChords(layout: lookup)?.last?.keyCode == 6)
      #expect(updated.importedKeyboardRoute?.bundleIdentifier == row.importedKeyboardRoute?.bundleIdentifier)
      #expect(updated.keyboardActivation == nil && updated.keyboardSequenceActivation == nil)
      #expect(saved.requiresActivationReview && !editor.matches(draft))
      if !reviewed {
        #expect(updated.importedKeyboardRoute == nil)
        let next = try #require(editor.renameDraft())
        try await editor.clearKeyboardShortcut(next)
        let cleared = try #require(ConfigurationReader.load(from: file).file)
        #expect(try !cleared.workflow(at: draft.address).hasTrigger && cleared.requiresActivationReview)
      }
      return
    }
  }
  Issue.record("No scoped binding accepted the Editor change")
}

@MainActor private func verifyDisabledGroup(_ editor: EditorConfiguration, file: URL) async throws {
  let group = try #require(editor.configurations.first?.groups.first {
    !$0.isEnabled && $0.applicationRule == .all && !$0.hasUserModes && $0.legacyFields == nil
  })
  editor.selectGroup(group.id)
  try await editor.addNextWindowWorkflow()
  let shortcuts = try #require(await editor.shortcutPresentation(layout: try? .current()))
  #expect(shortcuts.canEditShortcut && shortcuts.canEditSequence)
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
    $0.isEnabled && $0.applicationRule == .all && !$0.hasUserModes && $0.legacyFields == nil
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
