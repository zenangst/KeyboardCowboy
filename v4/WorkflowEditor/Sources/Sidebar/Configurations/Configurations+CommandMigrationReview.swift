import Configuration
import SwiftUI

extension SidebarSplit.ImportLegacyConfiguration {
  @Injectable
  struct CommandMigrationReview: View {
    let item: Preview.CommandReview
    let projection: String?
    let compare: () -> Void
    let close: () -> Void
    let verify: () -> Void
    let accept: () -> Void

    private var status: LocalizedStringKey {
      if item.accepted { return "Verified and accepted" }
      return item.status == .verified ? "Verified, awaiting acceptance" : "Unresolved — source preserved"
    }

    var content: some View {
      VStack(alignment: .leading, spacing: \.medium) {
        Text(item.name)
        Text(status).font(.caption)
        if !item.evidence.isEmpty {
          DisclosureGroup("Evidence") {
            ForEach(item.evidence, id: \.self) { Text($0).font(.caption) }
          }
        }
        if !item.isReviewable {
          DisclosureGroup("Source evidence") {
            Text(verbatim: item.source).font(.caption.monospaced()).textSelection(.enabled)
          }
        } else if let projection {
          Text(
            """
            Check the action, destination, enabled state, scope, trigger and timing. Leave unresolved \
            if behavior differs or is uncertain.
            """,
          )
          Text("Original v3 command").bold()
          Text(verbatim: item.source).font(.caption.monospaced()).textSelection(.enabled)
          Text("Projected v4 command and settings").bold()
          Text(verbatim: projection).font(.caption.monospaced()).textSelection(.enabled)
          HStack {
            Button("I Verified Equivalent Behavior", action: verify).disabled(item.status == .verified)
            Button(item.accepted ? "Accepted" : "Accept", action: accept)
              .disabled(item.status != .verified || item.accepted)
            Button("Close Comparison", action: close)
          }
          .buttonStyle(.borderless)
        } else {
          Button("Compare v3 and v4", action: compare)
        }
      }
    }
  }
}
