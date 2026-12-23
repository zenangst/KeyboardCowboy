import Commands
import Foundation
import KeyboardTriggers
import Migration

extension ConfigurationFile {
  /// The migration reviews original winners before marking individual rows in the full import.
  var reviewedOriginalBindings: [KeyboardActivation] {
    guard configurations.count == 1, let groups = configurations.first?.groups else { return [] }

    // Keep existing bindings (including mode and sequence prefixes and their Fn aliases) intact.
    let enabled = groups.filter(\.isEnabled).flatMap(\.keyboardClaimRows).filter(\.isEnabled)
    let generated = Set(groups.flatMap { group in
      (group.shortcutReservations ?? []).filter { $0.generatedModifiers != nil }.map(\.id)
    })
    let occupied = Set(enabled.flatMap {
      [
        $0.keyboardActivation?.keyCode,
        $0.keyboardModeActivation?.keyCode,
        $0.keyboardSequenceActivation?.chords.first?.keyCode,
      ].compactMap(\.self)
    })

    return groups.filter { $0.isEnabled && !$0.hasUserModes }.flatMap { group in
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
                  generated: generated.contains(other.id),
                )
              }) else { return nil }

        return route
      }
    }
  }

  /// The full v3 resolver is audited at migration. Fail closed if a later edit introduces a
  /// potential competing root, including a mode, partial sequence or dynamic workspace alias.
  private func mayClaimOriginal(
    key: String, isGlobalRepeat: Bool, workflow: ConfigurationDocument.Workflow, generated: Bool,
  ) -> Bool {
    let modifiers: Set<String> = isGlobalRepeat ? ["fn"] : ["$", "^", "~", "@"]
    func matches(_ label: String, _ saved: [KeyboardTriggers.Modifier]) -> Bool {
      guard label.lowercased() == key else { return false }

      let flags = Set(saved.map(\.rawValue))
      return flags == modifiers ||
        (flags.isSubset(of: modifiers) && (generated || workflow.workspaceToggleModifiers != nil))
    }
    if let binding = workflow.keyboardBinding {
      return binding.shortcuts.contains { matches($0.key, $0.modifiers ?? []) }
    }
    guard let trigger = workflow.trigger else { return false }

    let data = Data(trigger.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data) else { return true }

    do {
      return try V3KeyboardBinding.preview(data, as: .slotTrigger)?.contains { matches($0.key, $0.modifiers) } == true
    } catch {
      return true
    }
  }

  private func reviewedOriginalBinding(
    _ workflow: ConfigurationDocument.Workflow, in group: ConfigurationDocument.Group,
  ) -> KeyboardActivation? {
    guard workflow.isEnabled, let code = workflow.reviewedOriginalKeyCode, code < 128, !workflow.id.isEmpty,
          workflow.commands.count == 1, workflow.commands.first?.legacyPayload != nil ||
          workflow.commands.first?.kind == "applicationCommand" || workflow.commands.first?.isPlainRepeatLast == true,
          let binding = try? workflow.resolvedKeyboardBinding(), binding.allowRepeat == false,
          binding.holdDuration == nil, binding.leaderKey == nil, binding.keepLastPartialMatch == nil,
          binding.passthrough == nil, binding.shortcuts.count == 1, let shortcut = binding.shortcuts.first,
          let modifiers = shortcut.modifiers?.map(\.rawValue) else { return nil }

    let key = shortcut.key
    let chord: ConfigurationDocument.Workflow.KeyboardActivation
    switch workflow.executionSupport {
    case let .steps(steps):
      guard steps.count == 1, workflow.reviewedOriginalOpen != nil,
            key.utf8.count == 1, key.first?.isLowercase == true,
            modifiers.count == 4, Set(modifiers) == ["$", "^", "~", "@"],
            let bundles = reviewedBundles(group), bundles.count == 1,
            let bundle = bundles.first, bundle.contains("."), !bundle.contains("*") else { return nil }

      chord = .init(
        keyCode: code,
        modifiers: [.shift, .control, .option, .command],
        bundleIdentifier: bundle,
        consumesInput: true,
      )
    case .repeatLastWorkflow:
      guard !group.hasApplicationScope, key == ".", modifiers == ["fn"] else { return nil }

      chord = .init(keyCode: code, modifiers: [.function], consumesInput: true)
    default: return nil
    }
    return .init(workflowID: workflow.id, workflowName: workflow.name, chord: chord, peek: nil, originalKey: key)
  }

  private func reviewedBundles(_ group: ConfigurationDocument.Group) -> [String]? {
    if let scope = group.applicationScope { return scope.allowedBundleIdentifiers }
    guard let rule = group.rule?.archivedGroupScope, rule.list == .allowedBundleIdentifiers
    else { return nil }

    return rule.bundles
  }
}

public extension ConfigurationDocument.Workflow {
  /// Display only. Never use a truncated or fallback shortcut to decide ownership.
  func shortcutSummary() throws -> [KeyboardTriggers.SavedShortcut]? {
    if let keyboardBinding { return keyboardBinding.savedShortcuts }
    func bytes(_ archive: LegacyJSON?) throws -> Data? {
      guard let archive else { return nil }

      let data = Data(archive.source.utf8.prefix(4097))
      guard data.count <= 4096, ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data)
      else { throw ConfigurationWriter.SaveError.unsupportedSource }

      return data
    }
    return try V3KeyboardBinding.summary(trigger: bytes(trigger), field: bytes(keyboardShortcuts))
  }

  /// For original keyboard dispatch v3 opened the saved application URL. Never substitute a bundle-ID lookup.
  var reviewedOriginalOpen: (url: URL, command: Command.Application)? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard enabled.count == 1, let row = enabled.first, case let .application(command) = row.content,
          row.kind == "applicationCommand", command.meta.id == row.id,
          command.action == .open, command.modifiers.isEmpty,
          row.matchesSavedApplication(command)
    else { return nil }

    let path = command.application.path
    let id = command.application.bundleIdentifier
    guard path.hasPrefix("/"), id != "com.zenangst.Keyboard-Cowboy" else { return nil }

    let url = URL(fileURLWithPath: path)
    guard url.pathExtension == "app", let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
          let executable = bundle.executableURL,
          FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }

    return (url, command)
  }
}
