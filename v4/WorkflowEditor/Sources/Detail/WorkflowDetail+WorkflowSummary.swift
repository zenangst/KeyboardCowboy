import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowSummary: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layoutRevision = 0
    @State private var shortcutResult: (key: ShortcutKey, value: ShortcutPresentation)?

    private struct ShortcutKey: Equatable {
      let detail: Int
      let layout: Int
    }

    let workflow: ConfigurationDocument.Workflow
    let scroll: ScrollViewProxy

    var content: some View {
      let runBlocker = configuration.workflowRunBlocker
      let key = ShortcutKey(detail: configuration.detailRevision, layout: layoutRevision)
      let shortcuts = shortcutResult?.key == key ? shortcutResult?.value : nil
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
        if let shortcuts, let explanation = DetailSplit.unavailableTriggerExplanation(
          for: workflow, applicationRouteID: configuration.document?.file?.applicationActivation()?.workflowID,
          hasSavedEditableChord: shortcuts.editableChord != nil,
        ) {
          Label { Text(explanation) } icon: { Image(systemName: "info.circle") }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        ShortcutRow(workflow: workflow, shortcuts: shortcuts, detailRevision: key.detail)
        Divider()
        CommandsSection(commands: workflow.commands, scroll: scroll)
      }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layoutRevision &+= 1
      }
      .task(id: key) {
        guard key.detail == configuration.detailRevision, key.layout == layoutRevision else { return }

        let lookup = try? KeyCodeSystem.Layout.ShortcutLookup.current()
        let result = await configuration.shortcutPresentation(layout: lookup) { initial in
          publish(initial, for: key)
        }
        if let result { _ = publish(result, for: key) }
      }
    }

    private func publish(_ presentation: ShortcutPresentation, for key: ShortcutKey) -> Bool {
      guard !Task.isCancelled, key.detail == configuration.detailRevision,
            key.layout == layoutRevision, presentation.isCurrentLayout else { return false }

      shortcutResult = (key, presentation)
      return true
    }
  }
}
