import AppKit
import Configuration
import KeyCodeSystem
import ShortcutsFeature
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit {
  struct ImportLegacyConfiguration: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var pickingFile = false
    @State private var preparing = false
    @State private var preview: Preview?
    @State private var error: String?

    var body: some View {
      VStack(alignment: .leading) {
        Button("Import v3 Configuration…") { pickingFile = true }
          .disabled(preparing)
        if let error {
          Text(error).font(.caption).foregroundStyle(.secondary)
        }
      }
      .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { result in
        preparing = true
        Task { await review(result) }
      }
      .fileDialogDefaultDirectory(URL.homeDirectory.appending(path: ".config/keyboardcowboy"))
      .sheet(item: $preview) { preview in
        PreviewSheet(preview: preview)
      }
    }

    private func review(_ result: Result<URL, any Error>) async {
      defer { preparing = false }
      error = nil
      do {
        let url = try result.get()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let draft = try await ConfigurationWriter.prepareLegacyImport(from: url) {
          await ((try? Shortcuts.Catalog().refresh()) ?? []).map { ($0.name, $0.id) }
        }
        preview = try Preview(draft, native: configuration.groupEditingSnapshot)
      } catch {
        self.error = error.localizedDescription
      }
    }

    private struct Preview: Identifiable {
      struct Issue: Identifiable {
        let id = UUID()
        let name: String
        let location: String
        let reason: String
      }

      let id = UUID()
      let draft: ConfigurationWriter.LegacyImport
      let configurationCount: Int
      let groupCount: Int
      let workflowCount: Int
      let runnableWorkflows: [ConfigurationFile.ActivationReview.Workflow]
      let issues: [Issue]
      let conflicts: [ConfigurationWriter.MigrationConflict]
      let isReimport: Bool
      let commandReviews: [CommandReview]

      struct CommandReview: Identifiable {
        let address: ConfigurationWriter.WorkflowAddress
        let commandID: String
        let name: String
        let location: String
        let source: String
        var status: ConfigurationDocument.CommandRow.MigrationReview.Status?
        var accepted: Bool
        var evidence: [String]
        let isReviewable: Bool

        let id = UUID()
        let workflowOccurrence: UUID
      }

      @MainActor static func registrations(_ id: String) -> [GuardedApplicationLaunch.Registration] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
          .map(GuardedApplicationLaunch.Registration.init(url:))
      }

      @MainActor init(_ draft: ConfigurationWriter.LegacyImport, native: ConfigurationDocument?) throws {
        guard let file = draft.document.file else { throw ConfigurationWriter.SaveError.importRequired }

        var cache: [String: [GuardedApplicationLaunch.Registration]] = [:]
        func registrations(_ id: String) -> [GuardedApplicationLaunch.Registration] {
          if let cached = cache[id] { return cached }
          let apps = Self.registrations(id)
          cache[id] = apps
          return apps
        }
        self.draft = draft
        isReimport = native != nil
        conflicts = native.map { ConfigurationWriter.migrationConflicts(native: $0, incoming: draft.document) } ?? []
        commandReviews = file.configurations.flatMap { configuration in
          configuration.groups.flatMap { group in
            group.workflows.flatMap { workflow in
              let occurrence = UUID()
              return workflow.commands.compactMap { command -> CommandReview? in
                guard let source = command.legacyPayload?.source else { return nil }

                let review = try? file.migrationReview(
                  at: .init(configurationID: configuration.id, groupID: group.id, workflowID: workflow.id),
                  commandID: command.id, registrations: registrations,
                )
                return CommandReview(
                  address: .init(configurationID: configuration.id, groupID: group.id, workflowID: workflow.id),
                  commandID: command.id, name: command.name,
                  location: "\(configuration.name) › \(group.name) › \(workflow.name)",
                  source: source, status: review?.status, accepted: review?.accepted ?? false,
                  evidence: review?.evidence ?? [],
                  isReviewable: file.canReviewMigrationCommand(
                    at: .init(configurationID: configuration.id, groupID: group.id, workflowID: workflow.id),
                    commandID: command.id, registrations: registrations,
                  ),
                  workflowOccurrence: occurrence,
                )
              }
            }
          }
        }
        configurationCount = file.configurations.count
        runnableWorkflows = file.activationReview().runnableWorkflows

        var groupCount = 0
        var workflowCount = 0
        var issues: [Issue] = []
        let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current()
        for configuration in file.configurations {
          configuration
            .reviewLegacyKeyboardClaims(layout: layout, registrations: registrations) { group, workflow, reason in
              let location = "\(configuration.name) › \(group.name)"
              issues.append(Issue(name: workflow?.name ?? "Keyboard scope", location: location, reason: reason))
            }
          groupCount += configuration.groups.count
          for group in configuration.groups {
            workflowCount += group.workflows.count
            for workflow in group.workflows {
              for (index, command) in workflow.commands.enumerated() {
                let reason: String
                switch command.content {
                case let .invalid(message):
                  reason = message
                case .unsupported:
                  let alternative = command.kind == "scriptCommand" && command.isEffectivelyEnabled ? layout.flatMap {
                    file.selectionSearchAlternative(
                      at: .init(configurationID: configuration.id, groupID: group.id, workflowID: workflow.id),
                      layout: $0
                    )
                  } : nil
                  reason = "Unsupported command: \(command.kind ?? "Unknown")" + (alternative.map { ". \($0)" } ?? "")
                case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
                  reason = "Legacy Workspace commands cannot run in v4."
                case let .shortcut(shortcut) where UUID(uuidString: shortcut.shortcutIdentifier) == nil:
                  reason = "Choose an installed Shortcut to replace this unresolved legacy name."
                case .application, .open:
                  guard group.isEnabled, workflow.isEnabled,
                        let issue = command.applicationDestinationIssue(registrations: registrations) else { continue }

                  reason = issue
                default:
                  continue
                }
                let location = "\(configuration.name) › \(group.name) › \(workflow.name) › Command \(index + 1)"
                issues.append(Issue(name: command.name, location: location, reason: reason))
              }
            }
          }
        }
        self.groupCount = groupCount
        self.workflowCount = workflowCount
        self.issues = issues
      }
    }

    private struct PreviewSheet: View {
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

      private struct WorkflowSummary: Identifiable {
        let id: UUID
        let commands: [Preview.CommandReview]
      }

      private var workflowSummaries: [WorkflowSummary] {
        let groups = Dictionary(grouping: commandReviews, by: \.workflowOccurrence)
        return commandReviews.compactMap { item in
          guard let commands = groups[item.workflowOccurrence], commands.first?.id == item.id else { return nil }

          return WorkflowSummary(id: item.workflowOccurrence, commands: commands)
        }
      }

      var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
            "\(preview.runnableWorkflows.count) of \(preview.workflowCount) workflows can run manually after approval."
          )
          .font(.subheadline.bold())
          Text(
            """
            \(commandReviews.filter { $0.status == .verified }.count) of \(commandReviews.count) commands verified; \
            \(commandReviews.filter(\.accepted).count) accepted.
            """
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          Divider()
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
              if !preview.isReimport {
                Text("Command migration review")
                  .font(.subheadline.bold())
                  .accessibilityAddTraits(.isHeader)
                ForEach(workflowSummaries) { summary in
                  DisclosureGroup {
                    ForEach(summary.commands) { item in
                      VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                        Text(
                          item.accepted ? "Verified and accepted" : item
                            .status == .verified ? "Verified, awaiting acceptance" : "Unresolved — source preserved"
                        )
                        .font(.caption)
                        if !item.evidence.isEmpty {
                          DisclosureGroup("Evidence") {
                            ForEach(item.evidence, id: \.self) { Text($0).font(.caption) }
                          }
                        }
                        if item.isReviewable, let comparison, comparison.id == item.id {
                          Text(
                            """
                            Check the action, destination, enabled state, scope, trigger and timing. Leave unresolved \
                            if behavior differs or is uncertain.
                            """
                          )
                          Text("Original v3 command").bold()
                          Text(verbatim: item.source).font(.caption.monospaced()).textSelection(.enabled)
                          Text("Projected v4 command and settings").bold()
                          Text(verbatim: comparison.projection).font(.caption.monospaced()).textSelection(.enabled)
                          HStack {
                            Button("I Verified Equivalent Behavior") { update(item, status: .verified) }
                              .disabled(item.status == .verified)
                            Button(item.accepted ? "Accepted" : "Accept") { update(
                              item,
                              status: .verified,
                              accepted: true
                            ) }
                            .disabled(item.status != .verified || item.accepted)
                            Button("Close Comparison") { self.comparison = nil }
                          }
                          .buttonStyle(.borderless)
                        } else if item.isReviewable {
                          Button("Compare v3 and v4") {
                            do {
                              guard let file = draft.document.file
                              else { throw ConfigurationWriter.SaveError.importRequired }

                              comparison = try (
                                item.id,
                                file.migrationProjection(at: item.address, commandID: item.commandID)
                              )
                            } catch {
                              self.error = error.localizedDescription
                            }
                          }
                        } else {
                          DisclosureGroup("Source evidence") {
                            Text(verbatim: item.source).font(.caption.monospaced()).textSelection(.enabled)
                          }
                        }
                      }
                    }
                  } label: {
                    let commands = summary.commands
                    Text(
                      """
                      \(commands.first?.location ?? ""): \(commands.filter { $0.status == .verified }.count) of \
                      \(commands.count) verified, \(commands.filter(\.accepted).count) accepted
                      """
                    )
                  }
                }
              }
              if preview.isReimport {
                Text(
                  "Existing v4 values are kept. Incoming values are shown for review only; nothing is merged or saved."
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
                    VStack(alignment: .leading, spacing: 3) {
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
            """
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
        .padding(20)
        .frame(width: 550)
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
              """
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
}
