import Configuration
import KeyCodeSystem
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct ActivationWorkflowRow: View {
    typealias Route = ConfigurationFile.ImportedKeyboardRoute

    let workflow: ConfigurationFile.ActivationReview.Workflow
    let review: ConfigurationFile.ActivationReview?
    let layout: KeyCodeSystem.Layout?

    var content: some View {
      VStack(alignment: .leading) {
        Text(workflow.name)
        Text("\(workflow.configurationName) › \(workflow.groupName)")
          .font(.caption)
          .foregroundStyle(.secondary)
        if review != nil, let route = workflow.importedKeyboardRoute {
          triggerDetails(workflow, route: route)
          launchDetails(route)
          if let paths = route.guardedIncomingPaths {
            ForEach(paths.indices, id: \.self) { index in
              Text("Skips the standalone action during \(paths[index].map(\.display).joined(separator: " → ")).")
                .font(.caption)
            }
          }
        }
        if let route = review?.applicationActivation, route.workflowID == workflow.id {
          Text("Also runs when \(route.bundleIdentifier) becomes frontmost.")
            .font(.caption)
        }
        if let route = review?.keyboardActivations.first(where: { $0.workflowID == workflow.id }) {
          KeyboardActivationDetails(trigger: .chord(route), layout: layout)
        }
        if let route = review?.keyboardSequenceActivations.first(where: { $0.workflowID == workflow.id }) {
          KeyboardActivationDetails(trigger: .sequence(route), layout: layout)
        }
      }
    }
  }
}
