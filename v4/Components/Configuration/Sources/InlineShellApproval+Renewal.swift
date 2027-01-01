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
    let isManualRevocation: Bool

    var hasDurableEntries: Bool { manual.hasDurableEntries || keyboard.hasDurableEntries }
    var availableStores: [EditorStore] { [manual, keyboard].filter(\.isAvailable) }
    var receiptTrustComplete: Bool {
      manual.isAvailable && keyboard.isAvailable && (!keyboard.needsLayout(for: document) || layout != nil)
    }

    func matches(_ location: ConfigurationLocation) -> Bool {
      self.location.url == location.url && self.location.isDefault == location.isDefault
    }

    func requireCurrent(at location: ConfigurationLocation) throws {
      guard matches(location), try FileSystem.RevisionedFile.read(at: location.url) == document.source else {
        throw ConfigurationWriter.SaveError.conflict
      }
      guard location.isDefault else { return }

      for store in availableStores {
        guard try FileSystem.RevisionedFile.read(at: store.url) == store.revision else {
          throw ConfigurationWriter.SaveError.conflict
        }
      }
    }
  }

  struct EditorStore: Sendable {
    let url: URL
    let revision: Data?
    let entries: [Grant]
    let isAvailable: Bool

    init(at url: URL, read: Bool, allowingUnavailable: Bool = false) throws {
      self.url = url
      do {
        let revision = read ? try FileSystem.RevisionedFile.read(at: url) : nil
        entries = try grants(from: revision)
        self.revision = revision
        isAvailable = true
      } catch {
        guard allowingUnavailable else { throw error }

        revision = nil
        entries = []
        isAvailable = false
      }
    }

    var hasDurableEntries: Bool { entries.contains { $0.durableID != nil } }

    func needsLayout(for document: ConfigurationDocument) -> Bool {
      entries.contains { $0.durableID != nil && receiptMatchesSchema($0, of: document) }
    }
  }

  @MainActor public static func editorTrust(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
  ) throws -> EditorTrust {
    try editorTrust(in: document, at: location, keyboardLayout: KeyCodeSystem.Layout.ShortcutLookup.current)
  }

  @MainActor public static func editorTrustForManualRevocation(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
  ) throws -> EditorTrust {
    try editorTrust(
      in: document, at: location, forManualRevocation: true,
      keyboardLayout: KeyCodeSystem.Layout.ShortcutLookup.current,
    )
  }

  @MainActor static func editorTrust(
    in document: ConfigurationDocument, at location: ConfigurationLocation, forManualRevocation: Bool = false,
    keyboardLayout: () throws -> KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> EditorTrust {
    guard try FileSystem.RevisionedFile.read(at: location.url) == document.source else {
      throw ConfigurationWriter.SaveError.conflict
    }

    let manual = try EditorStore(
      at: manualApprovalURL(at: location), read: location.isDefault, allowingUnavailable: forManualRevocation,
    )
    let keyboard = try EditorStore(
      at: keyboardApprovalURL(at: location), read: location.isDefault, allowingUnavailable: forManualRevocation,
    )
    let layout: KeyCodeSystem.Layout.ShortcutLookup? = if !keyboard.needsLayout(for: document) {
      nil
    } else if forManualRevocation {
      try? keyboardLayout()
    } else {
      try keyboardLayout()
    }
    return EditorTrust(
      location: location, document: document, manual: manual,
      keyboard: keyboard, layout: layout, isManualRevocation: forManualRevocation,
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
    var retiresMissingIncarnations = true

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
        guard entry.durableID != nil, receiptMatchesSchema(entry, of: before), receiptMatchesSchema(entry, of: after)
        else { return entry }

        if retiresMissingIncarnations, retiresIncarnation(of: entry) {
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
