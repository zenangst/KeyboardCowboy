import Configuration

extension EditorConfiguration {
  func saveRevision(
    _ snapshot: ConfigurationDocument, while isCurrent: () -> Bool, preservingApprovals: Bool = true,
    update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws {
    guard let location, location.isDefault || location.allowsPrivateEditing else {
      throw ConfigurationWriter.SaveError.readOnlyLocation
    }
    guard isCurrent() else { throw ConfigurationWriter.SaveError.conflict }

    let trust = try preservingApprovals ? editorTrust(in: snapshot, at: location) : nil
    let edit = try await ConfigurationWriter.prepareEdit(in: snapshot, update: update)
    let guardedEdit = try await prepareApprovalCarry(edit, in: snapshot, at: location, trust: trust)
    try Task.checkCancellation()
    guard isCurrent() else { throw ConfigurationWriter.SaveError.conflict }

    try commitRevision(edit, carrying: guardedEdit, at: location)
  }

  func editorTrust(
    in snapshot: ConfigurationDocument, at location: ConfigurationLocation,
  ) throws -> InlineShellApproval.EditorTrust? {
    guard location.isDefault, !WorkflowEditorMain.isPrivateAcceptance else { return nil }

    return try InlineShellApproval.editorTrust(in: snapshot, at: location)
  }

  func prepareApprovalCarry(
    _ edit: ConfigurationWriter.Edit, in snapshot: ConfigurationDocument, at location: ConfigurationLocation,
    trust: InlineShellApproval.EditorTrust?,
  ) async throws -> ConfigurationWriter.EditorEdit? {
    // Staging a shortcut import also goes through saveRevision and always leaves activation pending.
    guard let trust, edit.document.file?.requiresActivationReview == false else { return nil }

    return try await ConfigurationWriter.prepareEditorEdit(edit, in: snapshot, at: location, trust: trust)
  }

  func commitRevision(
    _ edit: ConfigurationWriter.Edit, carrying guardedEdit: ConfigurationWriter.EditorEdit?,
    at location: ConfigurationLocation,
  ) throws {
    if let guardedEdit {
      try commitEditorEdit(guardedEdit, at: location)
    } else {
      try ConfigurationWriter.save(edit, at: location)
      acceptSave(edit.document)
    }
  }

  func commitEditorEdit(_ edit: ConfigurationWriter.EditorEdit, at location: ConfigurationLocation) throws {
    // Advance the baseline without yielding to the watcher, even if a receipt could not be saved.
    let confirmed = try ConfigurationWriter.saveEditorEdit(edit, at: location)
    acceptSave(edit.document, receiptsConfirmed: confirmed)
  }
}
