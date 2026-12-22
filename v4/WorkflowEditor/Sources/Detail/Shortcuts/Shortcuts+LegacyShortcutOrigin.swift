import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct LegacyShortcutOrigin: View {
    @Environment(EditorConfiguration.self) private var configuration
    let workflow: ConfigurationDocument.Workflow

    var content: some View {
      if let route = workflow.importedKeyboardRoute {
        VStack(alignment: .leading) {
          if let mapping = workflow.reviewedLayoutConversion {
            Text(
              """
              \(mapping.sourceID): \(mapping.original) → \(mapping.destination) (code \(mapping.code)) in \
              \(route.scopeDescription).
              """,
            )
          } else {
            Text("Original v3 shortcut in \(route.scopeDescription).")
          }
          Text(
            configuration.document?.file?.requiresActivationReview == true
              ? ShortcutStatus.pendingReview.message : "Saved in configuration. Live activation is not verified here.",
          )
        }
      } else if workflow.reviewedOriginalKeyCode != nil {
        Text("Reviewed original v3 shortcut")
      } else {
        Text("Original v3 Shortcut (Inactive)")
      }
    }
  }
}
