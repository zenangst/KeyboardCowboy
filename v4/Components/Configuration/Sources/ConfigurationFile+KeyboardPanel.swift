import Commands
import Foundation
import Migration

public extension ConfigurationDocument.CommandRow {
  var editableKeyboardPanel: KeyboardPanelAction? {
    guard kind == "keyboardPanel", legacyPayload == nil, !id.isEmpty, !hasConflictingIdentity,
          case let .keyboardPanel(action, macroID, meta) = content, meta.delay == nil,
          meta.notification == nil, meta.variableName == nil,
          action == .windowSwitcher ? macroID == nil : macroID?.isEmpty == false else { return nil }

    return action
  }

  internal var archivedKeyboardPanel: Content? {
    guard kind == "builtInCommand", case .unsupported = content, let legacyPayload else { return nil }

    let data = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let panel = try? V3KeyboardPanel.convert(data), panel.meta.id == id else { return nil }

    switch panel.kind {
    case .windowSwitcher:
      return .keyboardPanel(.windowSwitcher, macroID: nil, metadata: panel.meta)
    case let .macro(action):
      let selection: KeyboardPanelAction = action.kind == .record ? .recordMacro : .removeMacro
      return .keyboardPanel(selection, macroID: action.id, metadata: panel.meta)
    }
  }
}

public extension ConfigurationFile {
  mutating func setKeyboardPanel(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?,
    action: ConfigurationDocument.CommandRow.KeyboardPanelAction,
  ) throws {
    let current = try workflow(at: address)
    let switcher = action == .windowSwitcher
    if let commandID {
      guard let index = Self.uniqueIndex(commandID, in: current.commands) else {
        throw ConfigurationWriter.SaveError.commandNotFound
      }

      let row = current.commands[index]
      guard let previous = row.editableKeyboardPanel, (previous == .windowSwitcher) == switcher,
            case let .keyboardPanel(_, macroID, metadata) = row.content else {
        throw ConfigurationWriter.SaveError.unsupportedSource
      }
      guard previous != action else { return }

      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .keyboardPanel(action, macroID: macroID, metadata: metadata),
        )
      }
    } else {
      guard current.commands.isEmpty else { throw ConfigurationWriter.SaveError.unsupportedSource }

      let metadata = Command.Metadata(name: switcher ? "Window Switcher" : "Macro")
      try editWorkflow(at: address) {
        $0.execution = switcher ? "serial" : "concurrent"
        $0.commands.append(.init(
          id: metadata.id, name: metadata.name, isEnabled: true, kind: "keyboardPanel",
          content: .keyboardPanel(action, macroID: switcher ? nil : UUID().uuidString, metadata: metadata),
        ))
      }
    }
    if current.hasExplicitActivation { requiresActivationReview = true }
  }
}
