import Configuration
import ServiceIPC

extension EditorConfiguration {
  var workflowRunBlocker: String? {
    guard let workflow = selectedWorkflow else { return nil }
    guard !WorkflowEditorMain.isPrivateAcceptance else { return "Running workflows is disabled in the Private Editor." }
    guard !WorkflowEditorMain.isDevelopmentEditor
    else { return "Running workflows is unavailable in the development Editor." }
    guard reloadError == nil else { return ServiceIPC.Failure.staleConfiguration.localizedDescription }
    guard location?.isDefault == true, hasUserSnapshot, !isShowingSample, let file = document?.file else {
      return "Run requires a saved v4 workflow in the default configuration."
    }
    guard !workflow.id.isEmpty else { return "This workflow is missing a saved ID." }

    let blocker: ConfigurationFile.RunBlocker?
    do {
      let saved = try file.workflowForRun(workflow.id)
      blocker = file.executionSupport(for: saved).editorRunBlocker
    } catch {
      blocker = error
    }

    switch blocker {
    case nil: return nil
    case .pendingReview:
      return canReviewActivation
        ? "Pending approval. Use Review Activation before running this workflow."
        : "Pending activation review."
    case .notFound: return ServiceIPC.Failure.workflowNotFound.localizedDescription
    case .ambiguousID: return ServiceIPC.Failure.ambiguousWorkflowID.localizedDescription
    case .disabled: return ServiceIPC.Failure.workflowDisabled.localizedDescription
    case .unsupported: return ServiceIPC.Failure.unsupportedWorkflow.localizedDescription
    case .requiresExternalContext:
      if effectiveKeyboardShortcutIDs.contains(workflow.id) {
        return """
        This workflow needs context the Editor can’t provide. Use its shortcut or kc workflow run with the intended \
        app frontmost.
        """
      }
      return ServiceIPC.Failure.editorWorkflowRequiresExternalContext.localizedDescription
    }
  }
}
