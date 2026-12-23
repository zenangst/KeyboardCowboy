import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler.ClaimCandidate {
  func hideCommand() -> Command.Application? {
    let hide = scope.bundle != nil && signatures.count == 2 ? workflow.originalHideApplication : nil
    guard ordinaryScopedChord, scope.claims.count == 1, !shortcuts[0].modifiers.isEmpty,
          let command = workflow.originalHideApplication, command.application.bundleIdentifier == scope.bundle,
          let executable = Bundle(path: command.application.path)?.executableURL,
          FileManager.default.isExecutableFile(atPath: executable.path),
          (try? executable.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return hide }

    return command
  }

  func resolveControlDelay() -> Int? {
    guard root.workflowSignature.flags == CGEventFlags.maskControl.rawValue, root.keyCode <= 50,
          scope.supported, scope.bundle != nil, scope.claims.count == 1, envelope.count == 1, let fields,
          Set(fields.keys).isSubset(of: ["shortcuts", "holdDuration", "allowRepeat", "keepLastPartialMatch"]),
          ["allowRepeat", "keepLastPartialMatch"]
            .allSatisfy({ key in
              fields[key].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true }),
          signatures.count == shortcuts.count, (2 ... 3).contains(signatures.count),
          !signatures.dropFirst().contains(root),
          raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }) else { return nil }

    if fields["keepLastPartialMatch"] as? Bool == true {
      guard signatures.count == 2, sameModifiers, fields["allowRepeat"] as? Bool == false else { return nil }
    }
    if fields["holdDuration"] == nil { return 0 }
    guard let delay = workflow.legacyLeaderDelay, delay > 0 else { return nil }

    return delay
  }

  func isKeypadText() -> Bool {
    guard (controlDelay ?? 0) > 0, signatures.count == 2, shortcuts[1].modifiers.isEmpty,
          KeyCodeSystem.keypad.contains(Int(signatures[1].keyCode)),
          signatures[1].keyCode != kVK_ANSI_KeypadEnter,
          fields?["keepLastPartialMatch"] == nil, workflow.commands.count == 1,
          case let .text(command) = workflow.commands[0].content,
          case let .insertText(insertion) = command.kind,
          insertion.mode == .instant,
          !insertion.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    else { return false }

    return workflow.originalTextDigest != nil
  }

  /// With repeat enabled v3 forwards each edge of the single enabled key, not a complete tap.
  @inline(never) func replacementKey() -> ImportedKeyboardRoute.Key? {
    var binding = workflow
    if filtersDisabledKeys { binding.commands = workflow.commands.filter(\.isEffectivelyEnabled) }
    return binding.originalReplacement(
      layout: owner.layout,
      allowFixed: scope.supported,
      allowDelay: ordinaryScopedChord,
    )
  }

  func enabledLeaf() -> ConfigurationDocument.Workflow {
    var leafBinding = workflow
    if group.rule == nil,
       plainFunctionPath { leafBinding.commands = workflow.commands.filter(\.isEffectivelyEnabled) }
    return leafBinding
  }

  func isBulkLeaf() -> Bool {
    if functionLeaf, plainFunctionPath, fields?["allowRepeat"] as? Bool == false,
       case .windowSystem = leafBinding.commands[0].content { true } else { false }
  }

  func resolveModeSwitch() -> ImportedKeyboardRoute.ModeSwitch? {
    guard group.rule == nil, group.userModes == nil,
          group.legacyFields == nil, plainFunctionPath,
          signatures.count == 3,
          Set(signatures.map(\.keyCode)).count == 3,
          workflow.commands.first?.kind == "builtInCommand" || workflow.commands.first?.kind == "userMode",
          let fields, Set(fields.keys) == [
            "shortcuts",
            "allowRepeat",
            "holdDuration",
          ], fields["allowRepeat"] as? Bool == false,
          let hold = fields["holdDuration"] as? Double,
          (workflow.legacyLeaderDelay ?? 0) > 0,
          let ids = owner.file.legacyUserModeIDs[owner.configuration.id] else { return nil }

    return .init(workflow, ids: ids, hold: hold)
  }

  func resolvePlayback() -> Command.KeyboardSequence? {
    let playback = (ordinaryScopedChord || timedPlayback) && !shortcuts[0].modifiers.isEmpty
      ? workflow.originalMultiKeyPlayback(
        layout: owner.layout,
        allowNotification: ordinaryScopedChord && fields?["allowRepeat"] as? Bool == false,
      ) : nil
    // v3 checks all rows for direct rebinding, but plays only enabled rows in the runner.
    guard ordinaryChord, !shortcuts[0].modifiers.isEmpty,
          group.rule == nil || (ordinaryScopedChord && scope.claims.count == 1 && workflow.commands.count == 2 &&
            workflow.commands[0].id != workflow.commands[1].id &&
            workflow.commands.contains { $0.kind == "menuBarCommand" && !$0.isEffectivelyEnabled }),
          fields?["allowRepeat"] as? Bool != false, workflow.commands.count > 1 else { return playback }

    var enabled = workflow
    enabled.commands = workflow.commands.filter(\.isEffectivelyEnabled)
    guard let sequence = enabled.originalGeneratedKeyboardSequence(layout: owner.layout, allowReturn: false),
          sequence.meta.id == enabled.commands.first?.id, let keys = sequence.layoutPlayback?.keys,
          keys.count == 1, !keys[0].modifiers.isEmpty,
          group.rule == nil || enabled.originalReplacement(layout: owner.layout, allowFixed: false) != nil
    else { return playback }

    return sequence
  }

  private var filtersDisabledKeys: Bool {
    ordinaryScopedChord && scope.claims.count == 1 && !shortcuts[0].modifiers.isEmpty &&
      fields?["allowRepeat"] as? Bool != false && workflow.commands.count > 1 &&
      workflow.commands.allSatisfy(\.isKeyboardClaim)
  }
}
