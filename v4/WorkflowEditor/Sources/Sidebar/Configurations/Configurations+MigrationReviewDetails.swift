import SwiftUI

struct MigrationReviewDetails: View {
  let presentation: MigrationReviewPresentation

  var body: some View {
    VStack(alignment: .leading, spacing: \.sectionGap) {
      VStack(alignment: .leading, spacing: \.labelGap) {
        Text("Workflows preserved in the pending copy: \(presentation.preservedWorkflows)")
        Text("Workflows withheld from the pending copy: \(presentation.withheldWorkflows)")
        Text("Grant selections: none. Inclusion is for comparison only and does not change any permissions.")
          .foregroundStyle(.secondary)
      }
      .fixedSize(horizontal: false, vertical: true)
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: \.sectionGap) {
          section(
            "Keyboard shortcut permissions",
            description: "Keyboard permission can allow a script to run automatically when its shortcut matches.",
            rows: presentation.keyboard,
          )
          Divider()
          section(
            "Manual run permissions",
            description: "Manual permission covers only this command’s manual run.",
            rows: presentation.manual,
          )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityLabel("Script permission comparisons")
      .frame(height: 360)
    }
  }

  @ViewBuilder private func section(
    _ title: LocalizedStringKey, description: LocalizedStringKey, rows: [MigrationReviewPresentation.Row],
  ) -> some View {
    VStack(alignment: .leading, spacing: \.labelGap) {
      Text(title).font(.subheadline.bold()).accessibilityHeading(.h2)
      Text(description).foregroundStyle(.secondary)
      if rows.isEmpty {
        Text("No prior permissions to compare.")
      } else {
        let included = rows.count(where: \.isIncluded)
        let changed = rows.count { $0.classification == .changed }
        let unavailable = rows.count - included - changed
        Text("Prior effective permissions: \(rows.count)")
        Text("Included for review: \(included) · Changed: \(changed) · Unavailable: \(unavailable)")
      }
    }
    ForEach(rows) { MigrationPermissionRow(row: $0) }
  }
}
