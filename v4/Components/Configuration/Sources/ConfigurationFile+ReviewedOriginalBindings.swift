import Foundation

extension ConfigurationFile {
  /// The migration tool emits an isolated workflow only after auditing the full v3 cache.
  /// Do not infer consent from a legacy trigger or reuse ordinary (side-insensitive) chords.
  var reviewedOriginalBindings: [KeyboardActivation] {
    guard configurations.count == 1, let groups = configurations.first?.groups, groups.count == 1,
          let group = groups.first, group.isEnabled, group.userModes == nil,
          let rule = object(group.rule), Set(rule.keys).isSubset(of: ["id", "allowedBundleIdentifiers"]),
          let bundles = rule["allowedBundleIdentifiers"] as? [String], bundles.count == 1,
          let bundle = bundles.first, bundle.contains("."), !bundle.contains("*"),
          group.workflows.count == 1, let workflow = group.workflows.first, workflow.isEnabled,
          let code = workflow.reviewedOriginalKeyCode, code < 128, !workflow.id.isEmpty,
          workflow.applicationActivationBundleID == nil, workflow.keyboardActivation == nil,
          workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          workflow.commands.count == 1, workflow.commands.first?.legacyPayload != nil,
          case let .steps(steps) = workflow.executionSupport, steps.count == 1,
          case let .application(command) = steps[0], command.action == .open, command.modifiers.isEmpty,
          let trigger = object(workflow.trigger)?["keyboardShortcuts"] as? [String: Any],
          Set(trigger.keys) == ["allowRepeat", "shortcuts"], trigger["allowRepeat"] as? Bool == false,
          let shortcuts = trigger["shortcuts"] as? [[String: Any]], shortcuts.count == 1,
          let shortcut = shortcuts.first, let key = shortcut["key"] as? String,
          key.utf8.count == 1, key.first?.isLowercase == true,
          let modifiers = shortcut["modifiers"] as? [String], modifiers.count == 4,
          Set(modifiers) == ["$", "^", "~", "@"]
    else { return [] }

    let chord = ConfigurationDocument.Workflow.KeyboardActivation(
      keyCode: code, modifiers: [.shift, .control, .option, .command], bundleIdentifier: bundle, consumesInput: true,
    )
    return [.init(workflowID: workflow.id, workflowName: workflow.name, chord: chord, peek: nil, originalKey: key)]
  }

  private func object(_ json: LegacyJSON?) -> [String: Any]? {
    guard let json else { return nil }

    return (try? JSONSerialization.jsonObject(with: Data(json.source.utf8))) as? [String: Any]
  }
}
