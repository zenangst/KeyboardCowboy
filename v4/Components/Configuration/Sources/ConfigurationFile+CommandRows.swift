import Commands
import Foundation
import Migration

public extension ConfigurationDocument.CommandRow {
  var editableTextInsertion: Command.Text.Insertion? {
    guard !id.isEmpty, !hasConflictingIdentity, kind == nil || kind == "textCommand",
          case let .text(command) = content, case let .insertText(insertion) = command.kind else { return nil }

    return insertion
  }

  var editableRunShortcut: Command.Shortcut? {
    guard !id.isEmpty, kind == nil || kind == "runShortcut",
          case let .shortcut(command) = content, command.isValid,
          canRoundTripLegacyPayload("runShortcut", as: Command.Shortcut.self, accepting: {
            $0.meta.id == id && $0.isValid
          })
    else { return nil }

    return command
  }

  var editableKeyboardSequence: Command.KeyboardSequence? {
    // Playback is a native v4 command; there is no editable legacy equivalent.
    guard !id.isEmpty, kind == nil || kind == "keyboardSequence",
          case let .keyboardSequence(command) = content, command.isValid
    else { return nil }

    if let legacyPayload {
      guard kind == "keyboardSequence",
            let original = try? V3KeyboardCommand.archivedEditingSequence(legacyPayload.source),
            original.meta == command.meta else { return nil }
    }

    return command
  }

  /// An unresolved destination can be repaired; saving a new target still requires a supported path.
  var editableOpenCommand: Command.Open? {
    guard !id.isEmpty, !hasConflictingIdentity, kind == nil || kind == "openCommand",
          case let .open(command) = content, !command.path.isEmpty, !command.path.utf8.contains(0)
    else { return nil }

    if let application = command.application, !Command.Open.isBundleIdentifier(application.bundleIdentifier) {
      return nil
    }
    guard canRoundTripLegacyPayload("openCommand", as: Command.Open.self, accepting: { $0.meta.id == id })
    else { return nil }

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

  internal func matchesSavedApplication(_ command: Command.Application) -> Bool {
    canRoundTripLegacyPayload("applicationCommand", as: Command.Application.self, accepting: { $0 == command })
  }

  internal func canRoundTripLegacyPayload<Payload: Codable>(
    _ key: String, as type: Payload.Type, accepting: (Payload) -> Bool = { _ in true },
  ) -> Bool {
    legacyPayload == nil || archivedCommand(key, as: type).map(accepting) == true
  }

  internal func archivedCommand<Payload: Codable>(_ key: String, as type: Payload.Type) -> Payload? {
    guard let legacyPayload else { return nil }

    let source = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: source) else { return nil }

    return try? V3CommandEnvelope.exact(source, key: key, as: type)
  }
}

extension ConfigurationDocument.Workflow {
  var hasImportedShortcutSource: Bool {
    commands.contains { row in
      if row.legacyPayload != nil { return true }
      guard hasTrigger, !row.hasConflictingIdentity else { return false }

      return row.editableUserMode != nil || row.isPlainRepeatLast || row.systemAction != nil ||
        row.editableWindowFocus != nil || row.editableWindowTidy != nil ||
        row.editableWindowTiling != nil || row.editableWindowManagement != nil
    }
  }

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
  var isNativeKeyboardOutput: Bool {
    guard kind == "keyboardSequence", legacyPayload == nil, !id.isEmpty,
          case let .keyboardSequence(sequence) = content else { return false }

    return sequence.meta.id == id && sequence.isValid
  }

  var isKeyboardClaim: Bool { kind == "keyboardCommand" || isNativeKeyboardOutput }

  func duplicate(from workflowID: String, workflowIDs: [String: String] = [:]) throws -> Self {
    let rowID = UUID().uuidString
    let (content, isLiteralShell) = try duplicatedContent(from: workflowID, rowID: rowID)
    var copy = content
    if case let .runWorkflow(call) = copy, let target = workflowIDs[call.workflowID] {
      copy = .runWorkflow(.init(workflowID: target, meta: call.meta))
    }
    return .init(
      id: rowID, name: name, isEnabled: isEnabled, kind: kind, content: copy,
      legacyPayload: legacyPayload, inlineShellRevision: isLiteralShell || editableInlineJXA != nil ? UUID() : nil,
    )
  }

  func duplicatedContent(from workflowID: String, rowID: String) throws -> (Content, isLiteralShell: Bool) {
    // Legacy payloads may contain identities outside the typed command.
    let isLiteralShell = editableLiteralInlineShell != nil
    guard legacyPayload == nil || isLiteralShell
    else { throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication }

    switch content {
    case let .runWorkflow(call) where call.workflowID == workflowID:
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    case .legacyUserMode, .unresolvedUserMode, .unresolvedCommandLine, .appFocus, .selectionProducer, .outputJXA,
         .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    default: break
    }
    guard var metadata = content.commandMetadata else {
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }

    metadata.id = rowID
    return (content.replacingMetadata(metadata), isLiteralShell)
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
