import Configuration
import KeyCodeSystem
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
          hasSavedEditableChord: configuration.editableKeyboardShortcutChord(layout: try? .current()) != nil,
        ) {
          Label { Text(explanation) } icon: { Image(systemName: "info.circle") }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        ShortcutRow(workflow: workflow)
        Divider()
        CommandsSection(commands: workflow.commands, scroll: scroll)
      }
    }
  }
}
