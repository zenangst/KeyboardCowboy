import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationDocument.Workflow {
  var importedOriginalWindowFullscreen: Command.WindowManagement? {
    guard let command = originalWindowManagement, case .fullscreen = command.kind else { return nil }

    return command
  }

  var originalResizeChain: [Command.WindowManagement]? {
    struct ArchivedResize: Codable {
      let animationDuration: Double
      let kind: Command.WindowManagement.Kind
      let meta: Command.Metadata
    }

    guard execution == "concurrent", commands.count == 4, Set(commands.map(\.id)).count == 4 else { return nil }

    var single = self
    var edges = Set<Command.WindowManagement.Direction>()
    var result: [Command.WindowManagement] = []
    var growing: Bool?
    for row in commands {
      single.commands = [row]
      guard let command = single.originalEdgeResize, !row.id.isEmpty, command.meta.id == row.id,
            row.canRoundTripLegacyPayload("windowManagementCommand", as: ArchivedResize.self) else { return nil }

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
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          let envelope = (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any],
          Set(envelope.keys) == ["windowManagementCommand"],
          let payload = envelope["windowManagementCommand"] as? [String: Any],
          Set(payload.keys) == ["animationDuration", "kind", "meta"],
          let duration = payload["animationDuration"] as? NSNumber,
          CFGetTypeID(duration) != CFBooleanGetTypeID(), duration.doubleValue == 0,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          let archived = try? JSONDecoder().decode([String: Command.WindowManagement].self, from: Data(source.utf8)),
          archived["windowManagementCommand"] == command,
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
          rows.count == 1, let row = rows.first, row.isEffectivelyEnabled, row.kind == "keyboardCommand",
          case let .keyboardSequence(sequence) = row.content, sequence.isValid,
          let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let payload = envelope["keyboardCommand"] as? [String: Any],
          // v3's single-key rewrite and its repeat runner bypass the workflow command delay.
          let meta = payload["meta"] as? [String: Any], Set(meta.keys).isSubset(of: tap || allowDelay ? [
            "id",
            "name",
            "enabled",
            "delay",
          ] : ["id", "name", "enabled"]),
          case let .keyboardSequence(original) = ConfigurationReader.parseCommandContent(
            kind: "keyboardCommand",
            payload: payload,
          ),
          original == sequence, original.meta.isEnabled,
          let kind = payload["kind"] as? [String: Any], let wrapper = kind["key"] as? [String: Any],
          let command = wrapper["command"] as? [String: Any], let count = command["iterations"] as? NSNumber,
          CFGetTypeID(count) != CFBooleanGetTypeID(), count == 1 else { return nil }

    let key: Command.KeyboardSequence.LayoutPlayback.Key
    if let playback = sequence.layoutPlayback, playback.iterations == 1, playback.keys.count == 1 {
      key = playback.keys[0]
    } else {
      guard allowFixed, sequence.keys.count == 1, let saved = command["keyboardShortcuts"] as? [[String: Any]],
            let label = saved.first?["key"] as? String else { return nil }

      key = .init(label: label)
    }
    return Self.replacementKey(key, layout: layout)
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
          commands.count == 1, let command = commands.first, command.isEffectivelyEnabled,
          let payload = command.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)) else { return false }

    switch executionSupport {
    case .steps:
      if importedOriginalWindowFocus != nil { return true }
      if importedOriginalWindowFullscreen != nil { return true }
      guard let open = reviewedOriginalOpen, command.editableOpenAppCommand != nil else { return false }

      return open.command.meta.delay == nil && open.command.meta.notification == nil && open.command.meta
        .variableName == nil
    case .repeatLastWorkflow:
      guard case let .repeatLastWorkflow(meta) = command.content,
            let envelope = (try? JSONSerialization.jsonObject(with: Data(payload.source.utf8))) as? [String: Any],
            envelope.count == 1, let body = envelope["builtInCommand"] as? [String: Any], Set(body.keys) == [
              "kind",
              "meta",
            ],
            let metadata = body["meta"] as? [String: Any],
            Set(metadata.keys).isSubset(of: ["id", "name", "enabled"]) else { return false }

      return meta.delay == nil && meta.notification == nil && meta.variableName == nil
    default: return false
    }
  }
}
