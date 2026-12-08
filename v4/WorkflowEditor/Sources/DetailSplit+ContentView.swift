import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ContentView: View {
    private struct Removal {
      let revision: EditorConfiguration.RenameDraft
      let workflowLabel: String
      let callers: [String]
    }

    @Environment(EditorConfiguration.self) private var configuration
    @State private var rename: EditorConfiguration.RenameDraft?
    @State private var removal: Removal?
    @State private var isRemoving = false
    @State private var removalError: String?

    var content: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if let workflow = configuration.selectedWorkflow {
            workflowDetail(workflow)
              .id(configuration.workflowAddress)
          } else {
            Text("Select a workflow").foregroundStyle(.secondary)
          }
          if let removalError {
            Text(removalError).font(.caption).foregroundStyle(.red)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
      }
      .sheet(item: $rename) { draft in
        WorkflowName(draft: draft)
      }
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

    private func workflowDetail(_ workflow: ConfigurationDocument.Workflow) -> some View {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: 12) {
          VStack(alignment: .leading) {
            Text(workflow.name).font(.title2)
            if configuration.canRenameWorkflow {
              Button("Rename…") { rename = configuration.renameDraft() }
            }
          }
          Spacer()
          Button("Run Workflow", action: configuration.runSelectedWorkflow)
            .disabled(!configuration.canRunWorkflow || configuration.isRunningWorkflow)
            .help("Run the selected workflow from the current saved default configuration")
          EnableButton()
          if configuration.canRenameWorkflow {
            Button {
              confirmRemoval(of: workflow)
            } label: {
              Image(systemName: "trash")
            }
            .accessibilityLabel("Delete Workflow: \(workflow.name)")
            .help("Delete Workflow")
            .disabled(isRemoving)
          }
        }
        if let status = configuration.workflowRunStatus {
          Text(status)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if configuration.canRenameWorkflow {
          DuplicateWorkflowButton()
        }
        ShortcutRow(workflow: workflow)
        Divider()
        CommandsSection(commands: workflow.commands)
      }
    }

    private func confirmRemoval(of workflow: ConfigurationDocument.Workflow) {
      guard let revision = configuration.renameDraft(), let file = revision.snapshot.file,
            let selectedConfiguration = configuration.selectedConfiguration, let group = configuration.selectedGroup,
            revision.address.workflowID == workflow.id else { return }

      removalError = nil
      let location = "\(selectedConfiguration.name) › \(group.name)"
      removal = Removal(
        revision: revision, workflowLabel: "“\(workflow.name)” (\(workflow.id)) in \(location)",
        callers: file.workflowCallers(of: workflow.id),
      )
    }

    private func remove(_ removal: Removal) {
      isRemoving = true
      Task {
        defer { isRemoving = false }
        do {
          try await configuration.removeWorkflow(removal.revision)
        } catch {
          removalError = error.localizedDescription
        }
      }
    }
  }

  private struct DuplicateWorkflowButton: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
      VStack(alignment: .leading) {
        Button("Duplicate Workflow", action: duplicate)
          .disabled(isSaving)
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func duplicate() {
      guard !isSaving, let draft = configuration.renameDraft() else { return }

      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.duplicateWorkflow(draft)
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
