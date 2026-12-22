import AppKit
import Configuration
import KeyCodeSystem
import ShortcutsFeature
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit.ImportLegacyConfiguration {
  @Injectable
  struct ImportPreviewSheet: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var draft: ConfigurationWriter.LegacyImport
    @State private var commandReviews: [Preview.CommandReview]
    @State private var comparison: (id: UUID, projection: String)?
    let preview: Preview

    init(preview: Preview) {
      self.preview = preview
      _draft = State(initialValue: preview.draft)
      _commandReviews = State(initialValue: preview.commandReviews)
    }

    private struct MigrationSummary: Identifiable {
      let id: UUID
      let commands: [Preview.CommandReview]
    }

    private var workflowSummaries: [MigrationSummary] {
      let groups = Dictionary(grouping: commandReviews, by: \.workflowOccurrence)
      return commandReviews.compactMap { item in
        guard let commands = groups[item.workflowOccurrence], commands.first?.id == item.id else { return nil }

        return MigrationSummary(id: item.workflowOccurrence, commands: commands)
      }
    }

    var content: some View {
      VStack(alignment: .leading, spacing: \.sectionGap) {
        Text("Import v3 Configuration").font(.headline)
        Text(preview.draft.sourceName)
        Text(
          """
          \(preview.configurationCount) configurations, \(preview.groupCount) groups, \(preview.workflowCount) \
          workflows
          """,
        )
        .foregroundStyle(.secondary)
        Text(
          "\(preview.runnableWorkflows.count) of \(preview.workflowCount) workflows can run manually after approval.",
        )
        .font(.subheadline.bold())
        Text(
          """
          \(commandReviews.filter { $0.status == .verified }.count) of \(commandReviews.count) commands verified; \
          \(commandReviews.filter(\.accepted).count) accepted.
          """,
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        Divider()
        ScrollView {
          LazyVStack(alignment: .leading, spacing: \.sectionGap) {
            if !preview.isReimport {
              Text("Command migration review")
                .font(.subheadline.bold())
                .accessibilityAddTraits(.isHeader)
              ForEach(workflowSummaries) { summary in
                DisclosureGroup {
                  ForEach(summary.commands) { item in
                    CommandMigrationReview(
                      item: item, projection: comparison?.id == item.id ? comparison?.projection : nil,
                      compare: { compare(item) }, close: { comparison = nil },
                      verify: { update(item, status: .verified) },
                      accept: { update(item, status: .verified, accepted: true) },
                    )
                  }
                } label: {
                  let commands = summary.commands
                  Text(
                    """
                    \(commands.first?.location ?? ""): \(commands.filter { $0.status == .verified }.count) of \
                    \(commands.count) verified, \(commands.filter(\.accepted).count) accepted
                    """,
                  )
                }
              }
            }
            if preview.isReimport {
              Text(
                "Existing v4 values are kept. Incoming values are shown for review only; nothing is merged or saved.",
              )
              .font(.subheadline)
              if preview.conflicts.isEmpty {
                Text("No differences found. Existing workflows remain untouched.")
                  .foregroundStyle(.secondary)
              } else {
                Text("Incoming differences (\(preview.conflicts.count))")
                  .font(.subheadline.bold())
                  .accessibilityAddTraits(.isHeader)
                ForEach(preview.conflicts) { conflict in
                  VStack(alignment: .leading, spacing: \.labelGap) {
                    Text(conflict.location)
                    if let change = conflict.change {
                      Text(change).font(.caption).foregroundStyle(.secondary)
                    }
                    if !conflict.differences.isEmpty {
                      DisclosureGroup("Review incoming differences") {
                        ForEach(conflict.differences) { difference in
                          VStack(alignment: .leading) {
                            Text(difference.field).font(.caption.bold())
                            Text("Keep native: \(difference.native ?? "Missing")").font(.caption)
                            Text("Incoming: \(difference.incoming ?? "Missing")").font(.caption)
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
            Text("Items to review (\(preview.issues.count))")
              .font(.subheadline.bold())
              .accessibilityAddTraits(.isHeader)
            ForEach(preview.issues) { issue in
              VStack(alignment: .leading) {
                Text(issue.name)
                Text(issue.location).font(.caption).foregroundStyle(.secondary)
                Text(issue.reason).font(.caption)
              }
              .accessibilityElement(children: .combine)
            }
            if !preview.runnableWorkflows.isEmpty {
              Text("Workflows available after approval")
                .font(.subheadline.bold())
                .accessibilityAddTraits(.isHeader)
              ForEach(preview.runnableWorkflows, id: \.id) { workflow in
                VStack(alignment: .leading) {
                  Text(workflow.name)
                  Text("\(workflow.configurationName) › \(workflow.groupName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 270)
        Divider()
        Text(
          """
          Nothing runs on import. Review supported triggers before activation; unsupported triggers stay inactive. \
          The v3 file stays unchanged.
          """,
        )
        .foregroundStyle(.secondary)
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { dismiss() }
            .keyboardShortcut(.cancelAction)
          if !preview.isReimport {
            Button("Import for Review") { save() }
              .keyboardShortcut(.defaultAction)
          } else {
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
          }
        }
      }
      .padding(\.sheetInset)
      .frame(width: 550)
    }

    private func compare(_ item: Preview.CommandReview) {
      do {
        guard let file = draft.document.file else { throw ConfigurationWriter.SaveError.importRequired }

        comparison = try (item.id, file.migrationProjection(at: item.address, commandID: item.commandID))
      } catch {
        self.error = error.localizedDescription
      }
    }

    private func save() {
      do {
        try configuration.importLegacy(draft, approveAll: false)
        dismiss()
      } catch {
        self.error = error.localizedDescription
      }
    }

    private func update(
      _ item: Preview.CommandReview,
      status: ConfigurationDocument.CommandRow.MigrationReview.Status,
      accepted: Bool = false,
    ) {
      do {
        let evidence =
          [
            """
            User confirmed equivalent behavior after comparing the v3 command with the projected v4 command and \
            settings.
            """,
          ]
        draft = try ConfigurationWriter.updatingMigrationReview(
          draft, at: item.address, commandID: item.commandID, status: status, accepted: accepted,
          evidence: evidence,
          registrations: Preview.registrations,
        )
        if let index = commandReviews.firstIndex(where: { $0.id == item.id }) {
          commandReviews[index].status = status
          commandReviews[index].accepted = accepted
          commandReviews[index].evidence = evidence
        }
        error = nil
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
