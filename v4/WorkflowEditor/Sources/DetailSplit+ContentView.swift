import Configuration
import SwiftUI

extension DetailSplit {
  static func unavailableTriggerExplanation(
    for workflow: ConfigurationDocument.Workflow, applicationRouteID: @autoclosure () -> String?,
  ) -> String? {
    if workflow.applicationCompanionActivation != nil || workflow.applicationActivationBundleID != nil {
      guard applicationRouteID() != workflow.id else { return nil }

      return "The application trigger is preserved but cannot start this workflow in the current configuration."
    }
    guard workflow.trigger != nil, workflow.importedKeyboardRoute == nil else { return nil }

    return "The original trigger is preserved but has no matching v4 activation. It cannot start this workflow."
  }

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
    @State private var isSaving = false
    @State private var actionError: String?

    var content: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if let workflow = configuration.selectedWorkflow {
            workflowDetail(workflow)
              .padding(\.large)
              .id(configuration.workflowAddress)
          } else if configuration.selectedWorkflowIDs.count > 1 {
            Text("\(configuration.selectedWorkflowIDs.count) workflows selected").foregroundStyle(.secondary)
          } else {
            Text("Select a workflow").foregroundStyle(.secondary)
          }
          if let actionError {
            Text(actionError).font(.caption).foregroundStyle(.red)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
      }
      .tint(configuration.selectedGroup.map { Color(hex: $0.color) })
      .sheet(item: $rename) { draft in
        WorkflowName(draft: draft)
          .padding(\.large)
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
      let runBlocker = configuration.workflowRunBlocker
      return VStack(alignment: .leading, spacing: 16) {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(workflow.name)
              .font(.title2)
              .fixedSize(horizontal: false, vertical: true)
              .onTapGesture {
                rename = configuration.renameDraft()
              }
            Spacer()

            EnableButton()
          }

          ViewThatFits(in: .horizontal) {
            HStack { workflowActions(workflow, runBlocker: runBlocker) }
            VStack(alignment: .leading) { workflowActions(workflow, runBlocker: runBlocker) }
          }
        }
        if let status = runBlocker ?? configuration.workflowRunStatus {
          Text(status)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let explanation = DetailSplit.unavailableTriggerExplanation(
          for: workflow, applicationRouteID: configuration.document?.file?.applicationActivation()?.workflowID,
        ) {
          Label {
            Text(explanation)
          } icon: {
            Image(systemName: "info.circle")
          }
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          DisclosureGroup("Trigger migration report") {
            LabeledContent("Workflow", value: workflow.name)
            LabeledContent("Original trigger", value: "Preserved, read-only")
            LabeledContent("Trigger status", value: "No matching activation")
            Text("Any separately configured shortcut is independent of the original trigger.")
              .font(.caption)
          }
        }
        ShortcutRow(workflow: workflow)
        Divider()
        CommandsSection(commands: workflow.commands)
      }
    }

    @ViewBuilder
    private func workflowActions(_ workflow: ConfigurationDocument.Workflow, runBlocker: String?) -> some View {
      Button("Run Workflow", action: configuration.runSelectedWorkflow)
        .disabled(runBlocker != nil || configuration.isRunningWorkflow)
        .help(runBlocker ?? "Run the selected workflow from the current saved default configuration")

      if configuration.canRenameWorkflow {
        Menu {
          Button("Rename…") { rename = configuration.renameDraft() }
          Button("Duplicate Workflow", action: duplicate)
          Divider()
          Button("Delete Workflow…", role: .destructive) { confirmRemoval(of: workflow) }
        } label: {
          Label("Workflow Actions", systemImage: "ellipsis.circle")
            .labelStyle(.iconOnly)
        }
        .help("Workflow Actions")
        .disabled(isSaving)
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
