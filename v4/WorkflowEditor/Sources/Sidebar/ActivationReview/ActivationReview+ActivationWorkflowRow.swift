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
        ContentSplit.WorkflowRow(
          workflow: workflow.source, layout: layout, path: "\(workflow.configurationName) › \(workflow.groupName)",
        )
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
        ForEach(review?.keyboardActivations.filter { $0.workflowID == workflow.id } ?? [], id: \.routeID) { route in
          KeyboardActivationDetails(trigger: .chord(route), layout: layout)
        }
        let sequences = review?.keyboardSequenceActivations.filter { $0.workflowID == workflow.id } ?? []
        ForEach(sequences, id: \.routeID) { route in
          KeyboardActivationDetails(trigger: .sequence(route), layout: layout)
        }
      }
    }
  }
}
