import FileSystem
import Foundation
import KeyCodeSystem

extension InlineShellApproval {
  public struct EditorTrust: Sendable {
    let location: ConfigurationLocation
    let document: ConfigurationDocument
    let manual: EditorStore
    let keyboard: EditorStore
    let layout: KeyCodeSystem.Layout.ShortcutLookup?

    var hasDurableEntries: Bool { manual.hasDurableEntries || keyboard.hasDurableEntries }

    func matches(_ location: ConfigurationLocation) -> Bool {
      self.location.url == location.url && self.location.isDefault == location.isDefault
    }

    func requireCurrent(at location: ConfigurationLocation) throws {
      guard matches(location), try FileSystem.RevisionedFile.read(at: location.url) == document.source else {
        throw ConfigurationWriter.SaveError.conflict
      }
      guard location.isDefault else { return }
      guard try FileSystem.RevisionedFile.read(at: manual.url) == manual.revision,
            try FileSystem.RevisionedFile.read(at: keyboard.url) == keyboard.revision else {
        throw ConfigurationWriter.SaveError.conflict
      }
    }
  }

  struct EditorStore: Sendable {
    let url: URL
    let revision: Data?
    let entries: [Grant]

    init(at url: URL, read: Bool) throws {
      self.url = url
      revision = read ? try FileSystem.RevisionedFile.read(at: url) : nil
      entries = try grants(from: revision)
    }

    var hasDurableEntries: Bool { entries.contains { $0.durableID != nil } }
  }

  @MainActor public static func editorTrust(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
  ) throws -> EditorTrust {
    guard try FileSystem.RevisionedFile.read(at: location.url) == document.source else {
      throw ConfigurationWriter.SaveError.conflict
    }

    let manual = try EditorStore(at: manualApprovalURL(at: location), read: location.isDefault)
    let keyboard = try EditorStore(at: keyboardApprovalURL(at: location), read: location.isDefault)
    let layout = keyboard.hasDurableEntries ? try KeyCodeSystem.Layout.ShortcutLookup.current() : nil
    return EditorTrust(
      location: location, document: document, manual: manual,
      keyboard: keyboard, layout: layout,
    )
  }

  struct EditorShellTarget: Equatable, Sendable {
    let workflow: ConfigurationWriter.WorkflowAddress
    let commandID: String

    init(workflow: ConfigurationWriter.WorkflowAddress, commandID: String) {
      self.workflow = workflow
      self.commandID = commandID
    }

    init(key: Key) {
      workflow = ConfigurationWriter.WorkflowAddress(
        configurationID: key.configuration, groupID: key.group, workflowID: key.workflow,
      )
      commandID = key.command
    }
  }

  struct EditorReceiptUpdate: Sendable {
    let url: URL
    let predecessor: Data
    let replacement: Data
    let renewsTarget: Bool
  }

  struct EditorRenewal {
    let before: ConfigurationDocument
    let after: ConfigurationDocument
    let location: ConfigurationLocation
    let target: EditorShellTarget?

    func update(
      _ store: EditorStore, layout: KeyCodeSystem.Layout.ShortcutLookup? = nil,
    ) throws -> EditorReceiptUpdate? {
      guard store.hasDurableEntries, let predecessor = store.revision else { return nil }

      let beforeKeyboard = layout.flatMap { ReviewContext(document: before, layout: $0) }
      let afterKeyboard = layout.flatMap { ReviewContext(document: after, layout: $0) }
      guard layout == nil || (beforeKeyboard != nil && afterKeyboard != nil) else { return nil }

      var changed = false
      var renewsTarget = false
      let entries = try store.entries.compactMap { entry -> Grant? in
        try Task.checkCancellation()
        guard entry.durableID != nil else { return entry }

        if retiresIncarnation(of: entry) {
          changed = true
          return nil
        }
        guard let updated = try replacement(for: entry, beforeKeyboard: beforeKeyboard, afterKeyboard: afterKeyboard)
        else { return entry }

        changed = true
        if target == EditorShellTarget(key: entry.key), updated.sourceDigest != entry.sourceDigest {
          renewsTarget = true
        }
        return updated
      }
      guard changed else { return nil }

      return try EditorReceiptUpdate(
        url: store.url, predecessor: predecessor,
        replacement: JSONEncoder().encode(Store(entries: entries, revision: UUID())), renewsTarget: renewsTarget,
      )
    }

    private func retiresIncarnation(of entry: Grant) -> Bool {
      guard entry.key.location == location.snapshotDigest(for: Data()) else { return false }

      let address = EditorShellTarget(key: entry.key)
      guard let file = after.file, let candidate = row(at: address, in: after),
            let nonce = candidate.inlineShellRevision, hasUniqueShellRevision(nonce, in: file) else { return true }
      guard let old = row(at: address, in: before), old.inlineShellRevision != nonce,
            let oldSource = old.editableLiteralInlineShell?.source,
            let newSource = candidate.editableLiteralInlineShell?.source else { return false }

      return oldSource.utf8.elementsEqual(newSource.utf8)
    }

    private func row(
      at address: EditorShellTarget, in document: ConfigurationDocument,
    ) -> ConfigurationDocument.CommandRow? {
      guard let file = document.file, file.workflowIDCounts[address.workflow.workflowID] == 1,
            let workflow = try? file.workflow(at: address.workflow),
            let index = ConfigurationFile.uniqueIndex(address.commandID, in: workflow.commands),
            !workflow.commands[index].hasConflictingIdentity else { return nil }

      return workflow.commands[index]
    }

    private func replacement(
      for entry: Grant, beforeKeyboard: ReviewContext?, afterKeyboard: ReviewContext?,
    ) throws -> Grant? {
      guard let id = entry.durableID,
            let old = review(for: entry, in: before, keyboard: beforeKeyboard),
            old.grant.key == entry.key,
            canFollowEditorEdits(old),
            try durableGrant(for: old, id: id) == entry,
            let new = review(for: entry, in: after, keyboard: afterKeyboard),
            canFollowEditorEdits(new),
            hasSourceContinuity(from: old, to: new),
            let context = try editorExecutionContext(for: old, in: before, keyboard: beforeKeyboard),
            try editorExecutionContext(for: new, in: after, keyboard: afterKeyboard) == context
      else { return nil }

      return try durableGrant(for: new, id: id)
    }

    private func hasSourceContinuity(from old: Review, to new: Review) -> Bool {
      guard let oldNonce = old.grant.nonce, let newNonce = new.grant.nonce else { return false }

      if old.source.utf8.elementsEqual(new.source.utf8) { return oldNonce == newNonce }

      return target == EditorShellTarget(key: old.grant.key) && oldNonce != newNonce
    }

    private func review(for entry: Grant, in document: ConfigurationDocument, keyboard: ReviewContext?) -> Review? {
      let address = EditorShellTarget(key: entry.key)
      guard let review = makeReview(
        in: document, at: location, workflow: address.workflow, commandID: address.commandID, keyboard: keyboard != nil,
      ) else { return nil }
      guard let keyboard else { return review }
      guard var route = keyboard.routes[address.workflow.workflowID] else { return nil }

      restrict(&route, to: entry)
      return keyboardReview(review, route: route, context: keyboard, address: address.workflow)
    }
  }
}
