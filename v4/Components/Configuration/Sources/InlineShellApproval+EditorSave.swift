import FileSystem
import Foundation

public extension ConfigurationWriter {
  struct EditorEdit: Sendable {
    public let document: ConfigurationDocument
    public let renewsManual: Bool
    public let renewsKeyboard: Bool
    fileprivate let edit: Edit
    fileprivate let trust: InlineShellApproval.EditorTrust
    fileprivate let updates: [InlineShellApproval.EditorReceiptUpdate]
  }

  @MainActor static func prepareShellEdit(
    workflow: WorkflowAddress,
    commandID: String, source: String, trust: InlineShellApproval.EditorTrust, renew: Bool,
  ) async throws -> EditorEdit {
    let location = trust.location
    try trust.requireCurrent(at: location)
    let snapshot = trust.document
    let edit = try await prepareEdit(in: snapshot) { file in
      let saved = try file.workflow(at: workflow)
      guard file.workflowIDCounts[workflow.workflowID] == 1,
            let index = ConfigurationFile.uniqueIndex(commandID, in: saved.commands),
            !saved.commands[index].hasConflictingIdentity else { throw SaveError.commandNotFound }

      try file.setLiteralInlineShellSource(source, commandID: commandID, at: workflow)
    }
    return try await prepareEditorPublication(
      edit, in: snapshot, at: location, trust: trust,
      target: renew ? .init(workflow: workflow, commandID: commandID) : nil,
    )
  }

  @MainActor static func prepareEditorEdit(
    _ edit: Edit, in snapshot: ConfigurationDocument, at location: ConfigurationLocation,
    trust: InlineShellApproval.EditorTrust,
  ) async throws -> EditorEdit {
    try trust.requireCurrent(at: location)
    return try await prepareEditorPublication(edit, in: snapshot, at: location, trust: trust, target: nil)
  }

  /// A false result is a committed configuration whose approval updates could not all be confirmed.
  @MainActor static func saveEditorEdit(_ edit: EditorEdit, at location: ConfigurationLocation) throws -> Bool {
    let trust = edit.trust
    guard trust.matches(location), trust.layout?.isCurrent != false else { throw SaveError.conflict }

    let revisions = location.isDefault
      ? Dictionary(uniqueKeysWithValues: trust.availableStores.map { (editorCheckedURL($0.url), $0.revision) }) : [:]
    try save(edit.edit, at: location, checking: revisions)
    let published = publishEditorReceipts(edit, at: location)
    return published && trust.receiptTrustComplete
  }
}

extension ConfigurationWriter {
  @MainActor private static func publishEditorReceipts(_ edit: EditorEdit, at location: ConfigurationLocation) -> Bool {
    var complete = true
    for update in edit.updates {
      if update.url == edit.trust.keyboard.url, edit.trust.layout?.isCurrent != true {
        complete = false
        continue
      }
      do {
        try FileSystem.RevisionedFile.save(
          update.replacement, replacing: update.predecessor, at: editorCheckedURL(update.url),
          checking: [editorCheckedURL(location.url): edit.document.source],
        )
      } catch {
        complete = false
      }
    }
    guard !edit.updates.isEmpty else { return true }

    do {
      for update in edit.updates where try FileSystem.RevisionedFile.read(at: update.url) != update.replacement {
        complete = false
      }
      let document = try FileSystem.RevisionedFile.read(at: location.url)
      let hasKeyboardUpdate = edit.updates.contains { $0.url == edit.trust.keyboard.url }
      let layoutCurrent = !hasKeyboardUpdate || edit.trust.layout?.isCurrent == true
      return complete && document == edit.document.source && layoutCurrent
    } catch {
      return false
    }
  }

  @concurrent private static func prepareEditorPublication(
    _ edit: Edit, in snapshot: ConfigurationDocument, at location: ConfigurationLocation,
    trust: InlineShellApproval.EditorTrust, target: InlineShellApproval.EditorShellTarget?,
  ) async throws -> EditorEdit {
    guard edit.source == snapshot.source, trust.matches(location), trust.document.source == snapshot.source
    else { throw SaveError.conflict }
    guard edit.document.source != snapshot.source, trust.hasDurableEntries else {
      return EditorEdit(document: edit.document, renewsManual: false, renewsKeyboard: false, edit: edit, trust: trust,
                        updates: [])
    }
    guard var file = edit.document.file else { throw SaveError.unsupportedSource }

    file.inlineShellPublication = UUID()
    let document = try ConfigurationReader.parse(file.encoded())
    let publication = edit.replacingDocument(with: document)
    // Activation remains an independent gate; it cannot carry a receipt forward.
    guard edit.canRebindReceipts,
          !(snapshot.file?.requiresActivationReview == true && file.requiresActivationReview == false) else {
      return EditorEdit(document: document, renewsManual: false, renewsKeyboard: false, edit: publication, trust: trust,
                        updates: [])
    }

    let renewal = InlineShellApproval.EditorRenewal(
      before: snapshot, after: document, location: location, target: target,
      retiresMissingIncarnations: !trust.isManualRevocation,
    )
    let manual = try renewal.update(trust.manual)
    let keyboard = try trust.layout.flatMap { try renewal.update(trust.keyboard, layout: $0) }
    return EditorEdit(
      document: document, renewsManual: manual?.renewsTarget == true, renewsKeyboard: keyboard?.renewsTarget == true,
      edit: publication, trust: trust, updates: [manual, keyboard].compactMap(\.self),
    )
  }
}
