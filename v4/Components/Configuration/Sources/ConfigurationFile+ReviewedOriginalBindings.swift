import Commands
import Foundation

extension ConfigurationFile {
  /// The migration reviews original winners before marking individual rows in the full import.
  var reviewedOriginalBindings: [KeyboardActivation] {
    guard configurations.count == 1, let groups = configurations.first?.groups else { return [] }

    // Keep existing bindings (including mode and sequence prefixes and their Fn aliases) intact.
    let enabled = groups.filter(\.isEnabled).flatMap(\.workflows).filter(\.isEnabled)
    let occupied = Set(enabled.flatMap {
      [
        $0.keyboardActivation?.keyCode,
        $0.keyboardModeActivation?.keyCode,
        $0.keyboardSequenceActivation?.chords.first?.keyCode,
      ].compactMap(\.self)
    })

    return groups.filter { $0.isEnabled && $0.userModes == nil }.flatMap { group in
      group.workflows.compactMap { workflow -> KeyboardActivation? in
        guard let code = workflow.reviewedOriginalKeyCode, !occupied.contains(code),
              workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil,
              workflow.keyboardActivation == nil,
              workflow.keyboardSequenceActivation == nil, workflow.keyboardModeActivation == nil,
              let route = reviewedOriginalBinding(workflow, in: group), let key = route.originalKey,
              !enabled.contains(where: { other in
                other.id != workflow.id && mayClaimOriginal(
                  key: key,
                  isGlobalRepeat: route.chord.bundleIdentifier == nil,
                  workflow: other,
                )
              }) else { return nil }

        return route
      }
    }
  }

  /// The full v3 resolver is audited at migration. Fail closed if a later edit introduces a
  /// potential competing root, including a mode, partial sequence or dynamic workspace alias.
  private func mayClaimOriginal(key: String, isGlobalRepeat: Bool, workflow: ConfigurationDocument.Workflow) -> Bool {
    let value = object(workflow.trigger)?["keyboardShortcuts"]
    let chords = (value as? [String: Any])?["shortcuts"] as? [[String: Any]] ?? value as? [[String: Any]] ?? []
    let modifiers: Set<String> = isGlobalRepeat ? ["fn"] : ["$", "^", "~", "@"]
    return chords.contains { chord in
      guard (chord["key"] as? String)?.lowercased() == key else { return false }

      let flags = Set(chord["modifiers"] as? [String] ?? [])
      return flags == modifiers || (flags.isSubset(of: modifiers) && workflow.commands.contains {
        $0.kind == "bundledCommand" && $0.legacyPayload?.source.contains("\"appToggleModifiers\"") == true
      })
    }
  }

  private func reviewedOriginalBinding(
    _ workflow: ConfigurationDocument.Workflow, in group: ConfigurationDocument.Group,
  ) -> KeyboardActivation? {
    guard workflow.isEnabled, let code = workflow.reviewedOriginalKeyCode, code < 128, !workflow.id.isEmpty,
          workflow.commands.count == 1, workflow.commands.first?.legacyPayload != nil,
          let trigger = object(workflow.trigger)?["keyboardShortcuts"] as? [String: Any],
          Set(trigger.keys) == ["allowRepeat", "shortcuts"], trigger["allowRepeat"] as? Bool == false,
          let shortcuts = trigger["shortcuts"] as? [[String: Any]], shortcuts.count == 1,
          let shortcut = shortcuts.first, let key = shortcut["key"] as? String,
          let modifiers = shortcut["modifiers"] as? [String] else { return nil }

    let chord: ConfigurationDocument.Workflow.KeyboardActivation
    switch workflow.executionSupport {
    case let .steps(steps):
      guard steps.count == 1, workflow.reviewedOriginalOpen != nil,
            key.utf8.count == 1, key.first?.isLowercase == true,
            modifiers.count == 4, Set(modifiers) == ["$", "^", "~", "@"],
            let rule = object(group.rule), Set(rule.keys).isSubset(of: ["id", "allowedBundleIdentifiers"]),
            let bundles = rule["allowedBundleIdentifiers"] as? [String], bundles.count == 1,
            let bundle = bundles.first, bundle.contains("."), !bundle.contains("*") else { return nil }

      chord = .init(
        keyCode: code,
        modifiers: [.shift, .control, .option, .command],
        bundleIdentifier: bundle,
        consumesInput: true,
      )
    case .repeatLastWorkflow:
      guard group.rule == nil, key == ".", modifiers == ["fn"] else { return nil }

      chord = .init(keyCode: code, modifiers: [.function], consumesInput: true)
    default: return nil
    }
    return .init(workflowID: workflow.id, workflowName: workflow.name, chord: chord, peek: nil, originalKey: key)
  }

  private func object(_ json: LegacyJSON?) -> [String: Any]? {
    guard let json else { return nil }

    return (try? JSONSerialization.jsonObject(with: Data(json.source.utf8))) as? [String: Any]
  }
}

public extension ConfigurationDocument.Workflow {
  /// For original keyboard dispatch v3 opened the saved application URL. Never substitute a bundle-ID lookup.
  var reviewedOriginalOpen: (url: URL, command: Command.Application)? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard enabled.count == 1, let row = enabled.first, case let .application(command) = row.content,
          command.action == .open, command.modifiers.isEmpty, let source = row.legacyPayload?.source,
          let envelope = (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any],
          let raw = envelope["applicationCommand"] as? [String: Any], raw["action"] as? String == "open",
          raw["modifiers"] == nil || (raw["modifiers"] as? [String]) == [],
          let target = raw["application"] as? [String: Any],
          let path = target["path"] as? String, path.hasPrefix("/"), path == command.application.path,
          let id = target["bundleIdentifier"] as? String, id == command.application.bundleIdentifier,
          id != "com.zenangst.Keyboard-Cowboy" else { return nil }

    let url = URL(fileURLWithPath: path)
    guard url.pathExtension == "app", let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
          let executable = bundle.executableURL,
          FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }

    return (url, command)
  }
}
