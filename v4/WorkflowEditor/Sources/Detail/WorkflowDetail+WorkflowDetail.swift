import Configuration
import SwiftUI

extension DetailSplit {
  static func unavailableTriggerExplanation(
    for workflow: ConfigurationDocument.Workflow, applicationRouteID: @autoclosure () -> String?,
    hasSavedEditableChord: @autoclosure () -> Bool = false,
  ) -> String? {
    if workflow.applicationCompanionActivation != nil || workflow.applicationActivationBundleID != nil {
      guard applicationRouteID() != workflow.id else { return nil }

      return "The application trigger is preserved but cannot start this workflow in the current configuration."
    }
    guard workflow.hasTrigger, workflow.keyboardBinding == nil, workflow.importedKeyboardRoute == nil,
          !hasSavedEditableChord() else { return nil }

    return "The original trigger is preserved but has no matching v4 activation. It cannot start this workflow."
  }

  @Injectable
  struct WorkflowDetail: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Binding var rename: EditorConfiguration.RenameDraft?

    var content: some View {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: \.extraLarge) {
            if let workflow = configuration.selectedWorkflow {
              WorkflowSummary(workflow: workflow, scroll: proxy)
                .padding(\.large)
                .id(configuration.workflowAddress)
            } else if configuration.selectedWorkflowIDs.count > 1 {
              Text("\(configuration.selectedWorkflowIDs.count) workflows selected").foregroundStyle(.secondary)
            } else {
              Text("Select a workflow").foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .surface()
        }
        .toolbarFade()
      }
      .sheet(item: $rename) { draft in
        WorkflowName(draft: draft)
          .padding(\.large)
      }
    }
  }
}
