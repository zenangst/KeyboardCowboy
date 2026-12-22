import Configuration
import SwiftUI

extension SidebarSplit.ActivationWorkflowRow {
  @ViewBuilder func triggerDetails(_ workflow: ConfigurationFile.ActivationReview.Workflow, route: Route) -> some View {
    if let mapping = workflow.reviewedLayoutConversion {
      Text("Keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).").font(.caption)
      Text(
        """
        Converted \(mapping.output ? "output" : "trigger") from \(mapping.sourceID): \(mapping.original) → \
        \(mapping.destination) (physical code \(mapping.code)). Only active on the reviewed destination layout.
        """,
      )
      .font(.caption)
      if let fallback = mapping.globalFallback {
        Text("Overrides \(fallback.name) in \(fallback.bundle) only. The global shortcut still runs elsewhere.")
          .font(.caption)
      }
    } else {
      Text("Original keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).")
        .font(.caption)
    }
  }
}
