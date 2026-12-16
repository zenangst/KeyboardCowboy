import AppKit
import Configuration
import KeyCodeSystem
import ShortcutsFeature
import SwiftUI
import UniformTypeIdentifiers

extension SidebarSplit {
  struct ImportLegacyConfiguration: View {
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
        preview = try await Preview(ConfigurationWriter.prepareLegacyImport(from: url) {
          await ((try? Shortcuts.Catalog().refresh()) ?? []).map { ($0.name, $0.id) }
        })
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

      @MainActor init(_ draft: ConfigurationWriter.LegacyImport) throws {
        guard let file = draft.document.file else { throw ConfigurationWriter.SaveError.importRequired }

        self.draft = draft
        configurationCount = file.configurations.count
        runnableWorkflows = file.activationReview().runnableWorkflows

        var groupCount = 0
        var workflowCount = 0
        var issues: [Issue] = []
        var cache: [String: [GuardedApplicationLaunch.Registration]] = [:]
        func registrations(_ id: String) -> [GuardedApplicationLaunch.Registration] {
          if let cached = cache[id] { return cached }
          let apps = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(GuardedApplicationLaunch.Registration.init(url:))
          cache[id] = apps
          return apps
        }
        let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current()
        for configuration in file.configurations {
          configuration.reviewLegacyKeyboardClaims(layout: layout, registrations: registrations) { group, workflow, reason in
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
                    file.selectionSearchAlternative(at: .init(configurationID: configuration.id, groupID: group.id, workflowID: workflow.id), layout: $0)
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
      let preview: Preview

      var body: some View {
        VStack(alignment: .leading, spacing: 12) {
          Text("Import v3 Configuration").font(.headline)
          Text(preview.draft.sourceName)
          Text(
            "\(preview.configurationCount) configurations, \(preview.groupCount) groups, \(preview.workflowCount) workflows",
          )
          .foregroundStyle(.secondary)
          Text("\(preview.runnableWorkflows.count) of \(preview.workflowCount) workflows can run manually after approval.")
            .font(.subheadline.bold())
          Divider()
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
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
          Text("Nothing runs on import. Review supported triggers before activation; unsupported triggers stay inactive. The v3 file stays unchanged.")
            .foregroundStyle(.secondary)
          if let error {
            Text(error).font(.caption).foregroundStyle(.red)
          }
          HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
              .keyboardShortcut(.cancelAction)
            Button("Import for Review") { save(approveAll: false) }
              .keyboardShortcut(.defaultAction)
            if !preview.draft.requiresSeparateActivationReview {
              Button("Import and Approve All") { save(approveAll: true) }
            }
          }
        }
        .padding(20)
        .frame(width: 550)
      }

      private func save(approveAll: Bool) {
        do {
          try configuration.importLegacy(preview.draft, approveAll: approveAll)
          dismiss()
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
