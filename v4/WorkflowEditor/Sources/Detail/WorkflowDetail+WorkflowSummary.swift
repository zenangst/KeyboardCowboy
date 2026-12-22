import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowSummary: View {
    @Environment(EditorConfiguration.self) private var configuration

    let workflow: ConfigurationDocument.Workflow
    let scroll: ScrollViewProxy

    var content: some View {
      let runBlocker = configuration.workflowRunBlocker
      VStack(alignment: .leading, spacing: \.extraLarge) {
        HStack {
          Button("Run Workflow", action: configuration.runSelectedWorkflow)
            .buttonStyle(EditorButtonStyle(toolbar: true))
            .disabled(runBlocker != nil || configuration.isRunningWorkflow)
            .help(runBlocker ?? "Run the selected workflow from the current saved default configuration")
          if let runBlocker {
            let pending = !WorkflowEditorMain.isDevelopmentEditor && configuration.reloadError == nil &&
              configuration.document?.file?.requiresActivationReview == true
            InfoButton(
              title: "Why Run Workflow is unavailable", message: runBlocker,
              style: pending ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint),
            )
          }
        }
        if runBlocker == nil, let status = configuration.workflowRunStatus {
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
        CommandsSection(commands: workflow.commands, scroll: scroll)
      }
    }
  }
}
