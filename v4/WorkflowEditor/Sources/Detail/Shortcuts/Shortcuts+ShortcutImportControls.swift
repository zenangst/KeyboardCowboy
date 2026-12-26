import Configuration
import KeyCodeSystem
import SwiftUI

extension DetailSplit {
  @Injectable
  struct ShortcutImportControls: View {
    @State private var sources: [String] = []
    let workflow: ConfigurationDocument.Workflow
    let layout: KeyCodeSystem.Layout?
    let previewImport: () -> Void
    let previewWebApp: () -> Void
    let reviewDestination: (String) -> Void
    let previewLayout: (String) -> Void

    var content: some View {
      VStack(alignment: .leading) {
        Button("Use Saved Shortcut…", action: previewImport)
        if workflow.missingWebHandler != nil {
          Button("Preview Web App Copy…", action: previewWebApp)
        }
        let handler = workflow.wrapperOpenIdentifier ?? workflow.missingOrdinaryOpen?.application.bundleIdentifier
        if let identifier = handler {
          Button("Review App Destination…") { reviewDestination(identifier) }
        }
        if let lookup = try? layout?.legacyShortcutLookup(), workflow.needsLayoutReview(on: lookup) {
          Menu("Preview Saved Layout…") {
            ForEach(sources, id: \.self) { id in
              Button(id) { previewLayout(id) }
            }
          }
          .onAppear { sources = KeyCodeSystem.Layout.availableLayoutIDs }
        }
      }
    }

    static func importBlocker(for workflow: ConfigurationDocument.Workflow) -> String? {
      workflow.isEnabled ? nil : "Enable this workflow before importing its original shortcut."
    }
  }
}
