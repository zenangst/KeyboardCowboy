import Commands
import Foundation

public extension ConfigurationDocument.CommandRow {
  var editableRunShortcut: Command.Shortcut? {
    guard !id.isEmpty, kind == nil || kind == "runShortcut",
          case let .shortcut(command) = content, command.isValid,
          canRoundTripLegacyPayload("runShortcut", as: Command.Shortcut.self)
    else { return nil }

    return command
  }

  var editableKeyboardSequence: Command.KeyboardSequence? {
    // Playback is a native v4 command; there is no editable legacy equivalent.
    guard !id.isEmpty, kind == nil || kind == "keyboardSequence",
          case let .keyboardSequence(command) = content, command.layoutPlayback == nil, command.isValid
    else { return nil }

    if let legacyPayload {
      guard kind == "keyboardSequence",
            let envelope = try? JSONSerialization.jsonObject(with: Data(legacyPayload.source.utf8)) as? [String: Any],
            let payload = envelope["keyboardCommand"] as? [String: Any],
            case let .keyboardSequence(original) = ConfigurationReader.parseCommandContent(
              kind: "keyboardCommand",
              payload: payload,
            ),
            original.meta == command.meta else { return nil }
    }

    return command
  }

  var editableOpenCommand: Command.Open? {
    guard let command = roundTrippableOpenCommand, command.supportsSavedDestination(variables: []) else { return nil }

    return command
  }

  internal var roundTrippableOpenCommand: Command.Open? {
    guard !id.isEmpty, kind == nil || kind == "openCommand",
          case let .open(command) = content
    else { return nil }

    if let application = command.application, !Command.Open.isBundleIdentifier(application.bundleIdentifier) {
      return nil
    }
    guard canRoundTripLegacyPayload("openCommand", as: Command.Open.self) else { return nil }

    return command
  }

  var editableOpenAppCommand: Command.Application? {
    guard let command = editableApplicationCommand, command.action == .open else { return nil }

    return command
  }

  var editableApplicationCommand: Command.Application? {
    guard !id.isEmpty, kind == nil || kind == "applicationCommand",
          case let .application(command) = content, command.supportsManualExecution,
          canRoundTripLegacyPayload("applicationCommand", as: Command.Application.self)
    else { return nil }

    return command
  }

  internal func canRoundTripLegacyPayload<Payload: Codable>(
    _ key: String, as _: Payload.Type, accepting: (Payload) -> Bool = { _ in true },
  ) -> Bool {
    guard let legacyPayload else { return true }

    // A decoded import may have omitted fields that the editor cannot represent.
    let source = Data(legacyPayload.source.utf8)
    guard let envelope = try? JSONDecoder().decode([String: Payload].self, from: source),
          envelope.count == 1, let payload = envelope[key], accepting(payload),
          let encoded = try? JSONEncoder().encode(envelope)
    else { return false }

    return (try? ConfigurationWriter.canRoundTrip(source, as: encoded)) == true
  }
}

extension ConfigurationDocument.Workflow {
  var hasExplicitActivation: Bool {
    importedKeyboardRoute != nil || reviewedOriginalKeyCode != nil || keyboardActivation != nil ||
      keyboardModeActivation != nil
      || keyboardSequenceActivation != nil || applicationActivationBundleID != nil || applicationCompanionActivation !=
      nil
  }

  static var nextWindow: Self {
    let name = "Next Window"
    return .init(
      id: UUID().uuidString, name: name, isEnabled: true, commands: [.windowFocus(
        .moveFocusToNextWindowGlobal,
        name: name,
      )],
    )
  }
}

extension ConfigurationDocument.CommandRow {
  func duplicate(from workflowID: String, workflowIDs: [String: String] = [:]) throws -> Self {
    // Legacy payloads may contain identities outside the typed command.
    let isLiteralShell = editableLiteralInlineShell != nil
    guard legacyPayload == nil || isLiteralShell
    else { throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication }

    let rowID = UUID().uuidString
    switch content {
    case let .runWorkflow(call) where call.workflowID == workflowID:
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    case .dock, .showNotificationCenter, .legacyUserMode,
         .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    default: break
    }
    guard var metadata = content.commandMetadata else {
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }

    metadata.id = rowID
    var copy = content.replacingMetadata(metadata)
    if case let .runWorkflow(call) = copy, let target = workflowIDs[call.workflowID] {
      copy = .runWorkflow(.init(workflowID: target, meta: metadata))
    }
    return .init(
      id: rowID, name: name, isEnabled: isEnabled, kind: kind, content: copy,
      legacyPayload: legacyPayload, inlineShellRevision: isLiteralShell || editableInlineJXA != nil ? UUID() : nil,
    )
  }

  static func windowFocus(_ kind: Command.WindowFocus.Kind, name: String) -> Self {
    let command = Command.WindowFocus(kind: kind, meta: .init(name: name))
    return .init(
      id: command.meta.id, name: name, isEnabled: true, kind: "windowFocusCommand", content: .windowFocus(command),
    )
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableWindowFocus: Command.WindowFocus? {
    guard !id.isEmpty, kind == nil || kind == "windowFocusCommand",
          case let .windowFocus(command) = content, command.kind.isSupportedManually,
          canRoundTripLegacyPayload("windowFocusCommand", as: Command.WindowFocus.self)
    else { return nil }

    return command
  }
}
