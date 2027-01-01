import Configuration

extension EditorConfiguration {
  func manualInvocationDraft() -> RenameDraft? {
    guard let draft = manualInvocationSelection(),
          draft.snapshot.file?.canReviewManualInvocation(of: draft.address.workflowID) == true
    else { return nil }

    return draft
  }

  func approveManualInvocation(_ draft: RenameDraft) async throws {
    guard let location, let current = manualInvocationDraft(), current.address == draft.address, matches(draft)
    else { throw ConfigurationWriter.SaveError.conflict }

    let trust = try editorTrust(in: draft.snapshot, at: location)
    let edit = try await ConfigurationWriter.prepareManualInvocationOptIn(in: draft.snapshot, workflow: draft.address)
    let guardedEdit = try await prepareApprovalCarry(edit, in: draft.snapshot, at: location, trust: trust)
    try Task.checkCancellation()
    guard matches(draft) else { throw ConfigurationWriter.SaveError.conflict }

    try commitRevision(edit, carrying: guardedEdit, at: location)
  }

  func manualInvocationRevocationDraft() -> RenameDraft? {
    guard let draft = manualInvocationSelection(),
          draft.snapshot.file?.canRevokeManualInvocation(at: draft.address) == true else { return nil }

    return draft
  }

  func revokeManualInvocation(_ draft: RenameDraft) async throws {
    guard let location, let current = manualInvocationRevocationDraft(), matches(draft),
          current.address == draft.address else { throw ConfigurationWriter.SaveError.conflict }

    let edit = try await ConfigurationWriter.prepareManualInvocationRevocation(
      in: draft.snapshot, workflow: draft.address,
    )
    let guardedEdit = try? await prepareApprovalCarry(
      edit, in: draft.snapshot, at: location,
      trust: InlineShellApproval.editorTrustForManualRevocation(in: draft.snapshot, at: location),
    )
    try Task.checkCancellation()
    guard self.location?.url == location.url, matches(draft) else { throw ConfigurationWriter.SaveError.conflict }

    if let guardedEdit, (try? commitEditorEdit(guardedEdit, at: location)) != nil { return }

    // A sidecar or layout race cannot block revocation. The raw save still checks the workflow revision.
    try ConfigurationWriter.save(edit, at: location)
    acceptSave(edit.document, receiptsConfirmed: false)
  }

  private func manualInvocationSelection() -> RenameDraft? {
    guard !WorkflowEditorMain.isPrivateAcceptance, !WorkflowEditorMain.isDevelopmentEditor,
          location?.isDefault == true else { return nil }

    return renameDraft()
  }
}
