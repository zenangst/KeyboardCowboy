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
    @State private var isSaving = false
    @State private var actionError: String?

    var content: some View {
      Menu {
        Button("Rename…") { rename = configuration.renameDraft() }
        Button("Duplicate Workflow", action: duplicate)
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
  }
}
