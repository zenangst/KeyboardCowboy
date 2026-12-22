import Configuration
import SwiftUI

extension DetailSplit.LegacyShortcutDetails {
  @Injectable
  struct ShortcutScriptReview: View {
    let review: ShortcutImport
    let cancel: () -> Void
    let commit: () -> Void

    var content: some View {
      VStack(alignment: .leading, spacing: \.sectionGap) {
        Text("Review Newly Available Script Shortcuts").font(.headline)
        if let route = try? review.file.workflow(at: review.revision.address).importedKeyboardRoute {
          Text(verbatim: "\(route.keys.map(\.display).joined(separator: " → ")) · \(route.scopeDescription)")
        }
        Text(
          """
          Importing “\(review.revision.name)” makes \(review.proposals.count) other shortcuts eligible for review. \
          Only the selected shortcut will be imported. This grants no script or Shortcut permissions. Existing \
          approvals are unchanged.
          """,
        )
        List(review.proposals, id: \.workflowID) { proposal in
          VStack(alignment: .leading) {
            Text(verbatim: "\(proposal.group) › \(proposal.name)")
            Text(
              verbatim: """
              \(proposal.route.keys.map(\.display).joined(separator: " → ")) · \(proposal.route.scopeDescription)
              """,
            )
            Text(verbatim: proposal.workflowID).font(.caption).foregroundStyle(.secondary)
          }
        }
        Text("Automatic triggers will pause until you review the configuration again.")
        HStack {
          Spacer()
          Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
          Button("Stage Selected Shortcut Only", action: commit)
        }
      }
      .padding()
      .frame(minWidth: 540, minHeight: 380)
    }
  }
}
