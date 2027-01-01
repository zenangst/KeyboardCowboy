import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowActions: View {
    private struct Removal {
      let revision: EditorConfiguration.RenameDraft
      let workflowLabel: String
      let callers: [String]
    }

    @Environment(EditorConfiguration.self) private var configuration
    @Binding var rename: EditorConfiguration.RenameDraft?
    @State private var removal: Removal?
    @State private var manualReview: EditorConfiguration.RenameDraft?
    @State private var manualRevocation: EditorConfiguration.RenameDraft?
    @State private var isSaving = false
    @State private var actionError: String?

    var content: some View {
      Menu {
        Button("Rename…") { rename = configuration.renameDraft() }
        Button("Duplicate Workflow", action: duplicate)
        if let draft = configuration.manualInvocationDraft() {
          Button("Allow Manual Runs…") { manualReview = draft }
        } else if let draft = configuration.manualInvocationRevocationDraft() {
          Button("Revoke Manual Runs…") { manualRevocation = draft }
        }
        Divider()
        Button("Delete Workflow…", role: .destructive) {
          if let workflow = configuration.selectedWorkflow { confirmRemoval(of: workflow) }
        }
      } label: {
        Label("Workflow Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Workflow Actions")
      .disabled(isSaving)
      .alert("Allow Manual Runs?", isPresented: Binding(
        get: { manualReview != nil }, set: { if !$0 { manualReview = nil } },
      ), presenting: manualReview) { draft in
        Button("Cancel", role: .cancel) {}
        Button("Allow Manual Runs") {
          saveManualRuns { try await configuration.approveManualInvocation(draft) }
        }
      } message: { draft in
        Text(
          """
          Allow “\(draft.name)” to run by workflow ID in this configuration revision without its original trigger \
          or that trigger’s app scope. This includes nested Run Workflow calls and eligible manual replay. \
          Edits to workflow content clear this permission. Script approvals are separate.
          """,
        )
      }
      .alert("Revoke Manual Runs?", isPresented: Binding(
        get: { manualRevocation != nil }, set: { if !$0 { manualRevocation = nil } },
      ), presenting: manualRevocation) { draft in
        Button("Cancel", role: .cancel) {}
        Button("Revoke Manual Runs") {
          saveManualRuns { try await configuration.revokeManualInvocation(draft) }
        }
      } message: { draft in
        Text(
          """
          Stop “\(draft.name)” from running by workflow ID. Its original trigger stays in place. \
          Script approvals that can’t safely carry forward to the new revision will need review again.
          """,
        )
      }
      .alert("Couldn’t edit workflow", isPresented: Binding(
        get: { actionError != nil }, set: { if !$0 { actionError = nil } },
      )) {
        Button("OK") {}
      } message: { Text(actionError ?? "") }
      .alert("Delete Workflow?", isPresented: Binding(
        get: { removal != nil },
        set: { if !$0 { removal = nil } },
      ), presenting: removal) { removal in
        if removal.callers.isEmpty {
          Button("Cancel", role: .cancel) {}
            .keyboardShortcut(.defaultAction)
          Button("Delete Workflow", role: .destructive) { remove(removal) }
        } else {
          Button("OK", role: .cancel) {}
        }
      } message: { removal in
        if removal.callers.isEmpty {
          Text("\(removal.workflowLabel) will be permanently deleted.")
        } else {
          let reason = ConfigurationWriter.SaveError.workflowReferenced(removal.callers).localizedDescription
          Text("\(removal.workflowLabel) cannot be deleted.\n\n\(reason)")
        }
      }
    }

    private func confirmRemoval(of workflow: ConfigurationDocument.Workflow) {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file,
            let selectedConfiguration = configuration.selectedConfiguration, let group = configuration.selectedGroup,
            revision.address.workflowID == workflow.id else { return }

      actionError = nil
      let location = "\(selectedConfiguration.name) › \(group.name)"
      removal = Removal(
        revision: revision, workflowLabel: "“\(workflow.name)” (\(workflow.id)) in \(location)",
        callers: file.workflowCallers(of: workflow.id),
      )
    }

    private func remove(_ removal: Removal) {
      isSaving = true
      Task {
        defer { isSaving = false }
        do {
          try await configuration.removeWorkflow(removal.revision)
        } catch {
          actionError = error.localizedDescription
        }
      }
    }

    private func duplicate() {
      guard !isSaving, let draft = configuration.renameDraft() else { return }

      isSaving = true
      actionError = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.duplicateWorkflow(draft)
        } catch {
          actionError = error.localizedDescription
        }
      }
    }

    private func saveManualRuns(_ action: @escaping () async throws -> Void) {
      isSaving = true
      actionError = nil
      Task {
        defer { isSaving = false }
        do {
          try await action()
        } catch {
          actionError = error.localizedDescription
        }
      }
    }
  }
}
