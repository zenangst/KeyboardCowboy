import Commands
import Foundation

extension ConfigurationFile {
  mutating func migrateLegacyApplicationTriggers() {
    // v3 selects a configuration; the Service currently resolves one application rule per file.
    guard configurations.count == 1, let configuration = configurations.first,
          configuration.legacyFields == nil else { return }

    let counts = workflowIDCounts
    struct Candidate {
      let group: Int
      let workflow: Int
      let bundle: String
      let companion: ConfigurationDocument.Workflow.ApplicationCompanionActivation?
    }
    var candidate: Candidate?
    for (groupIndex, group) in configuration.groups.enumerated() {
      guard group.isEnabled, group.rule == nil, group.userModes == nil, group.legacyFields == nil else { continue }

      for (workflowIndex, workflow) in group.workflows.enumerated() {
        guard workflow.isEnabled, !workflow.id.isEmpty, counts[workflow.id] == 1,
              workflow.legacyFields == nil, workflow.metadata == nil, workflow.keyboardShortcuts == nil,
              workflow.execution == nil || workflow.execution == "serial" || workflow.execution == "concurrent",
              let trigger = workflow.legacyApplicationTrigger,
              Self.isExactBundleID(trigger.bundle), trigger.bundle != Self.serviceBundleIdentifier else { continue }

        let eligible = configuration.userModes == nil && trigger.contexts == ["frontMost"]
        let windowFocus = eligible && workflow.supportsApplicationFocus
        let companion = workflow.migratedApplicationCompanion
        guard windowFocus || companion != nil else { continue }
        guard candidate == nil else { return }

        candidate = Candidate(group: groupIndex, workflow: workflowIndex, bundle: trigger.bundle, companion: companion)
      }
    }
    if let candidate {
      if let companion = candidate.companion {
        configurations[0].groups[candidate.group].workflows[candidate.workflow]
          .applicationCompanionActivation = companion
      } else {
        configurations[0].groups[candidate.group].workflows[candidate.workflow]
          .applicationActivationBundleID = candidate.bundle
      }
    }
  }
}

extension ConfigurationDocument.Workflow {
  var legacyApplicationTrigger: (bundle: String, contexts: Set<String>)? {
    guard let trigger else { return nil }

    let data = Data(trigger.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          envelope.count == 1, let entries = envelope["application"] as? [[String: Any]],
          entries.count == 1, let entry = entries.first,
          Set(entry.keys) == ["id", "contexts", "application"], entry["id"] is String,
          let contexts = entry["contexts"] as? [String], !contexts.isEmpty,
          Set(contexts).count == contexts.count, Set(contexts).isSubset(of: ["launched", "frontMost"]),
          let app = entry["application"] as? [String: String],
          Set(app.keys).isSubset(of: ["bundleIdentifier", "bundleName", "displayName", "path"]),
          app["bundleName"] != nil, app["path"] != nil, let bundle = app["bundleIdentifier"] else { return nil }

    return (bundle, Set(contexts))
  }

  fileprivate var migratedApplicationCompanion: ApplicationCompanionActivation? {
    guard let command = applicationCompanionCommand, let trigger = legacyApplicationTrigger,
          let row = commands.first(where: \.isEffectivelyEnabled), row.editableOpenAppCommand == command,
          let archived = row.legacyPayload,
          command.application.bundleIdentifier != trigger.bundle,
          command.application.bundleIdentifier != ConfigurationFile.serviceBundleIdentifier,
          (try? JSONDecoder().decode(
            [String: Command.Application].self,
            from: Data(archived.source.utf8),
          ))?["applicationCommand"] == command
    else { return nil }

    return .init(
      bundleIdentifier: trigger.bundle,
      contexts: trigger.contexts.sorted().compactMap(ApplicationCompanionActivation.Context.init(rawValue:)),
      command: command,
    )
  }
}

private extension ConfigurationDocument.Workflow {
  var supportsApplicationFocus: Bool {
    guard commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, row.legacyPayload != nil,
          let command = row.editableWindowFocus else { return false }

    return (command.kind == .moveFocusToNextWindowGlobal || command.kind == .moveFocusToPreviousWindowGlobal)
      && command.meta.notification == nil && command.meta.delay == nil && command.meta.variableName == nil
  }
}
