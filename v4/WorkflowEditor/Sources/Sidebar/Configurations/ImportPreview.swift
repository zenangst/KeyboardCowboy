import AppKit
import Configuration
import KeyCodeSystem

extension SidebarSplit.ImportLegacyConfiguration {
  struct Preview: Identifiable {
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
      NSWorkspace.shared
        .urlsForApplications(withBundleIdentifier: id)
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
      commandReviews = Self.reviews(file, registrations: registrations)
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
              let address = ConfigurationWriter.WorkflowAddress(
                configurationID: configuration.id, groupID: group.id, workflowID: workflow.id,
              )
              guard let reason = Self.issue(
                command, in: file, context: (address, layout),
                registrations: registrations, enabled: group.isEnabled && workflow.isEnabled,
              ) else { continue }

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

    private static func reviews(
      _ file: ConfigurationFile, registrations: (String) -> [GuardedApplicationLaunch.Registration],
    ) -> [CommandReview] {
      file.configurations.flatMap { configuration in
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
    }

    private static func issue(
      _ command: ConfigurationDocument.CommandRow, in file: ConfigurationFile,
      context: (ConfigurationWriter.WorkflowAddress, KeyCodeSystem.Layout.LegacyShortcutLookup?),
      registrations: (String) -> [GuardedApplicationLaunch.Registration],
      enabled: Bool,
    ) -> String? {
      let (address, layout) = context
      switch command.content {
      case let .invalid(message):
        return message
      case .unsupported:
        let alternative = command.kind == "scriptCommand" && command.isEffectivelyEnabled ? layout.flatMap {
          file.selectionSearchAlternative(
            at: address,
            layout: $0,
          )
        } : nil
        return "Unsupported command: \(command.kind ?? "Unknown")" + (alternative.map { ". \($0)" } ?? "")
      case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace:
        return "Legacy Workspace commands cannot run in v4."
      case let .shortcut(shortcut) where UUID(uuidString: shortcut.shortcutIdentifier) == nil:
        return "Choose an installed Shortcut to replace this unresolved legacy name."
      case .application, .open:
        return enabled ? command.applicationDestinationIssue(registrations: registrations) : nil
      default: return nil
      }
    }
  }
}
