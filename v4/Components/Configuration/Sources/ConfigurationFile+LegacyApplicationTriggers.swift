import Foundation

extension ConfigurationFile {
  mutating func migrateLegacyApplicationTriggers() {
    // v3 selects a configuration; the Service currently resolves one application rule per file.
    guard configurations.count == 1, let configuration = configurations.first,
          configuration.userModes == nil, configuration.legacyFields == nil else { return }

    let counts = workflowIDCounts
    var candidate: (group: Int, workflow: Int, bundle: String)?
    for (groupIndex, group) in configuration.groups.enumerated()
      where group.isEnabled && group.rule == nil && group.userModes == nil && group.legacyFields == nil
    {
      for (workflowIndex, workflow) in group.workflows.enumerated() {
        guard workflow.isEnabled, !workflow.id.isEmpty, counts[workflow.id] == 1,
              workflow.legacyFields == nil, workflow.metadata == nil, workflow.keyboardShortcuts == nil,
              workflow.execution == nil || workflow.execution == "serial" || workflow.execution == "concurrent",
              workflow.commands.count == 1, let row = workflow.commands.first, row.isEffectivelyEnabled,
              row.legacyPayload != nil, let command = row.editableWindowFocus,
              command.kind == .moveFocusToNextWindowGlobal || command.kind == .moveFocusToPreviousWindowGlobal,
              command.meta.notification == nil, command.meta.delay == nil, command.meta.variableName == nil,
              let bundle = workflow.legacyFrontmostBundleIdentifier,
              Self.isExactBundleID(bundle), bundle != Self.serviceBundleIdentifier else { continue }
        guard candidate == nil else { return }

        candidate = (groupIndex, workflowIndex, bundle)
      }
    }
    if let candidate {
      configurations[0].groups[candidate.group].workflows[candidate.workflow].applicationActivationBundleID = candidate.bundle
    }
  }
}

extension ConfigurationDocument.Workflow {
  var legacyFrontmostBundleIdentifier: String? {
    guard let trigger else { return nil }

    let data = Data(trigger.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          envelope.count == 1, let entries = envelope["application"] as? [[String: Any]],
          entries.count == 1, let entry = entries.first,
          Set(entry.keys) == ["id", "contexts", "application"], entry["id"] is String,
          entry["contexts"] as? [String] == ["frontMost"],
          let app = entry["application"] as? [String: String],
          Set(app.keys).isSubset(of: ["bundleIdentifier", "bundleName", "displayName", "path"]),
          app["bundleName"] != nil, app["path"] != nil else { return nil }

    return app["bundleIdentifier"]
  }
}
