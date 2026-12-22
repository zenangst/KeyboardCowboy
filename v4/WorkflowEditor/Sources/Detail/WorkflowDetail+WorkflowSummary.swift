import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowSummary: View {
    @Environment(EditorConfiguration.self) private var configuration

    let workflow: ConfigurationDocument.Workflow
    let onRename: () -> Void
    let onDelete: () -> Void
    let onDuplicate: () -> Void
    let isSaving: Bool

    var content: some View {
      let runBlocker = configuration.workflowRunBlocker
      VStack(alignment: .leading, spacing: \.extraLarge) {
        VStack(alignment: .leading, spacing: \.large) {
          HStack {
            WorkflowIconStack(commands: workflow.commands)
            Text(workflow.name)
              .font(.title2)
              .fixedSize(horizontal: false, vertical: true)
              .onTapGesture(perform: onRename)
            Spacer()
            EnableButton()
          }

          WorkflowActions(
            runBlocker: runBlocker, onRename: onRename,
            onDelete: onDelete, onDuplicate: onDuplicate, isSaving: isSaving,
          )
        }
        if let status = runBlocker ?? configuration.workflowRunStatus {
          Text(status).font(.caption).foregroundStyle(.secondary)
        }
        if let explanation = DetailSplit.unavailableTriggerExplanation(
          for: workflow, applicationRouteID: configuration.document?.file?.applicationActivation()?.workflowID,
        ) {
          Label { Text(explanation) } icon: { Image(systemName: "info.circle") }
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
  }
}
