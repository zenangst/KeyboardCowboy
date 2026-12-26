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
    let incompleteWorkflowCount: Int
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
      let incomplete = file.incompleteMigrationWorkflowIDs
      runnableWorkflows = file.activationReview().runnableWorkflows.filter { !incomplete.contains($0.id) }

      let groups = file.configurations.flatMap(\.groups)
      groupCount = groups.count
      workflowCount = groups.reduce(0) { $0 + $1.workflows.count }
      incompleteWorkflowCount = groups.flatMap(\.workflows).count { incomplete.contains($0.id) }
      issues = Self.reviewIssues(file, incomplete: incomplete, registrations: registrations)
    }

    @MainActor private static func reviewIssues(
      _ file: ConfigurationFile, incomplete: Set<String>,
      registrations: (String) -> [GuardedApplicationLaunch.Registration],
    ) -> [Issue] {
      var issues: [Issue] = []
      let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      for configuration in file.configurations {
        configuration
          .reviewLegacyKeyboardClaims(layout: layout, registrations: registrations) { group, workflow, reason in
            let location = "\(configuration.name) › \(group.name)"
            issues.append(Issue(name: workflow?.name ?? "Keyboard scope", location: location, reason: reason))
          }
        for group in configuration.groups {
          for workflow in group.workflows {
            if incomplete.contains(workflow.id) {
              issues.append(Issue(
                name: workflow.name, location: "\(configuration.name) › \(group.name) › \(workflow.id)",
                reason: "Review the entire workflow, including disabled commands and called workflows.",
              ))
            }
            for (index, command) in workflow.commands.enumerated() {
              let address = ConfigurationWriter.WorkflowAddress(
                configurationID: configuration.id, groupID: group.id, workflowID: workflow.id,
              )
              guard let reason = Self.issue(
                command, in: file, context: (address, layout),
                registrations: registrations, enabled: group.isEnabled && workflow.isEnabled,
              ) else { continue }

              let location = "\(configuration.name) › \(group.name) › \(workflow.name) › Command \(index + 1)"
              issues.append(Issue(
                name: command.editorDisplayName, location: "\(location) › \(command.id)", reason: reason,
              ))
            }
          }
        }
      }
      return issues
    }

    private static func reviews(
      _ file: ConfigurationFile, registrations: (String) -> [GuardedApplicationLaunch.Registration],
    ) -> [CommandReview] {
      file.configurations.flatMap { configuration in
        configuration.groups.flatMap { group in
          group.workflows.flatMap { workflow in
            let occurrence = UUID()
            return workflow.commands.compactMap { command -> CommandReview? in
              guard let diagnostic = command.migrationDiagnostic else { return nil }

              let address = ConfigurationWriter.WorkflowAddress(
                configurationID: configuration.id, groupID: group.id, workflowID: workflow.id,
              )
              let review = try? file.migrationReview(
                at: address, commandID: command.id, registrations: registrations,
              )
              return CommandReview(
                address: address,
                commandID: command.id, name: command.editorDisplayName,
                location: "\(configuration.name) › \(group.name) › \(workflow.name)",
                source: diagnostic.originalSource, status: review?.status, accepted: review?.accepted ?? false,
                evidence: review?.evidence ?? [],
                isReviewable: file.canReviewMigrationCommand(
                  at: address, commandID: command.id, registrations: registrations,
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
      if let retired = command.retiredCommandName {
        return "\(retired) was retired in v4. The original command is preserved, not converted."
      }
      switch command.content {
      case let .invalid(message):
        return message
      case let .unresolvedUserMode(_, id, name, _, _):
        return "Missing User Mode: \(name) (\(id)). This workflow cannot run."
      case .selectionProducer, .outputJXA, .unsupported:
        let alternative = command.kind == "scriptCommand" && command.isEffectivelyEnabled ? layout.flatMap {
          file.selectionSearchAlternative(
            at: address,
            layout: $0,
          )
        } : nil
        return EditorCommandKindLabel.unsupportedDescription(for: command.kind) +
          (alternative.map { ". \($0)" } ?? "")
      case let .shortcut(shortcut) where UUID(uuidString: shortcut.shortcutIdentifier) == nil:
        return "Choose an installed Shortcut to replace this unresolved legacy name."
      case .application, .open:
        return enabled ? command.applicationDestinationIssue(registrations: registrations) : nil
      default: return nil
      }
    }
  }
}
