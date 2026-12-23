import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

extension ConfigurationDocument.Workflow {
  var importedOriginalWindowFullscreen: Command.WindowManagement? {
    guard let command = originalWindowManagement, case .fullscreen = command.kind else { return nil }

    return command
  }

  var originalResizeChain: [Command.WindowManagement]? {
    guard execution == "concurrent", commands.count == 4, Set(commands.map(\.id)).count == 4 else { return nil }

    var single = self
    var edges = Set<Command.WindowManagement.Direction>()
    var result: [Command.WindowManagement] = []
    var growing: Bool?
    for row in commands {
      single.commands = [row]
      guard let command = single.originalEdgeResize else { return nil }

      let grow: Bool
      let edge: Command.WindowManagement.Direction
      switch command.kind {
      case let .increaseSize(_, direction, _, true): (grow, edge) = (true, direction)
      case let .decreaseSize(_, direction, true): (grow, edge) = (false, direction)
      default: return nil
      }
      guard growing == nil || growing == grow, edges.insert(edge).inserted else { return nil }

      growing = grow
      result.append(command)
    }
    return result
  }

  var originalEdgeResize: Command.WindowManagement? {
    guard let command = originalWindowManagement, command.kind.isValid else { return nil }

    switch command.kind {
    case let .increaseSize(by, direction, _, _), let .decreaseSize(by, direction, _):
      guard by > 0, [.leading, .trailing, .top, .bottom].contains(direction) else { return nil }

      return command
    default: return nil
    }
  }

  var originalWindowManagement: Command.WindowManagement? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          row.kind == "windowManagementCommand",
          case let .windowManagement(command) = row.content,
          !row.id.isEmpty, command.meta.id == row.id,
          row.legacyPayload == nil || row.archivedWindowManagement == command,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          case let .steps(steps) = executionSupport, steps.count == 1
    else { return nil }

    return command
  }
}

extension ConfigurationDocument.Workflow {
  func originalReplacement(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowFixed: Bool,
    tap: Bool = false,
    allowDelay: Bool = false,
  ) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    let rows = tap ? commands.filter(\.isEffectivelyEnabled) : commands
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          rows.count == 1, let row = rows.first, row.isEffectivelyEnabled,
          case let .keyboardSequence(sequence) = row.content, sequence.isValid else { return nil }

    if row.isNativeKeyboardOutput {
      guard sequence.meta.notification == nil, sequence.meta.variableName == nil,
            tap || allowDelay || sequence.meta.delay == nil else { return nil }

      if let playback = sequence.layoutPlayback {
        guard playback.iterations == 1, playback.keys.count == 1 else { return nil }

        return Self.replacementKey(playback.keys[0], layout: layout)
      }
      guard allowFixed, sequence.keys.count == 1, sequence.keys[0].modifiers.isEmpty,
            let key = Command.KeyboardSequence.LayoutPlayback.Key(fixedKeyCode: sequence.keys[0].keyCode)
      else { return nil }

      return Self.replacementKey(key, layout: layout)
    }

    guard row.kind == "keyboardCommand", let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          // v3's single-key rewrite and its repeat runner bypass the workflow command delay.
          let original = try? V3KeyboardCommand.archivedReplacement(from: data, allowDelay: tap || allowDelay),
          original.sequence == sequence || original.sequence.reviewedPlayback == sequence,
          allowFixed || sequence.layoutPlayback != nil else { return nil }

    return Self.replacementKey(sequence.layoutPlayback?.keys.first ?? original.key, layout: layout)
  }
}

extension ConfigurationDocument.Workflow {
  static func replacementKey(
    _ key: Command.KeyboardSequence.LayoutPlayback.Key,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    guard let code = layout.keyCode(for: key.label, expectedFixedCode: key.expectedKeyCode),
          let outputCode = UInt16(exactly: code) else { return nil }

    let modifiers = key.modifiers.compactMap { KeyboardTriggers.Modifier(rawValue: $0.rawValue) }
    guard modifiers.count == key.modifiers.count else { return nil }

    let flags = KeyCodeSystem.legacyOutputFlags(
      label: key.label,
      code: outputCode,
      modifiers: modifiers.reduce(into: []) { $0.formUnion($1.flags) },
    )
    return .init(
      display: (modifiers.map(\.rawValue) + [key.label]).joined(separator: " "),
      code: outputCode,
      flags: flags.rawValue,
    )
  }

  var isOrdinaryOriginalKeyboardAction: Bool {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let command = commands.first, command.isEffectivelyEnabled else { return false }

    switch executionSupport {
    case .steps:
      if importedOriginalWindowFocus != nil { return true }
      if importedOriginalWindowFullscreen != nil { return true }
      guard let open = reviewedOriginalOpen, command.editableOpenAppCommand != nil else { return false }

      return open.command.meta.delay == nil && open.command.meta.notification == nil && open.command.meta
        .variableName == nil
    case .repeatLastWorkflow: return command.isPlainRepeatLast
    default: return false
    }
  }
}
