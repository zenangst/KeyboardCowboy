import ApplicationCatalog
import Commands
import Foundation

public extension ConfigurationFile {
  static let keyboardPeekModifiers: [Command.Application.Modifier] = [.onlyIfNotRunning, .waitForAppToLaunch]

  func checkKeyboardPeekEligibility(at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard !workflow.id.isEmpty, workflowIDCounts[workflow.id] == 1, workflow.importedKeyboardRoute == nil,
          workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          let chord = workflow.keyboardActivation, chord.modeID == nil, chord.isImportedWorkflowShortcut == nil,
          explicitActivationWorkflows.contains(where: { $0.id == workflow.id }),
          workflow.commands.allSatisfy({ !$0.isEffectivelyEnabled })
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek }
  }

  static func isKeyboardPeekTarget(_ bundleIdentifier: String) -> Bool {
    Command.Open.isBundleIdentifier(bundleIdentifier)
      && bundleIdentifier.caseInsensitiveCompare(serviceBundleIdentifier) != .orderedSame
  }

  func editableKeyboardPeek(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> Command.Application? {
    guard !commandID.isEmpty, let workflow = try? workflow(at: address),
          let index = Self.uniqueIndex(commandID, in: workflow.commands) else { return nil }

    let row = workflow.commands[index]
    guard row.legacyPayload == nil, !row.hasConflictingIdentity, row.kind == nil || row.kind == "applicationCommand",
          case let .application(command) = row.content, command.action == .peek,
          Self.isKeyboardPeekTarget(command.application.bundleIdentifier),
          command.modifiers.isSubset(of: Self.keyboardPeekModifiers)
    else { return nil }

    if row.isEffectivelyEnabled,
       let active = keyboardActivations().first(where: { $0.workflowID == address.workflowID })?.peek {
      return active.meta.id == commandID ? active : nil
    }

    guard row.kind == "applicationCommand", workflowIDCounts[workflow.id] == 1 else { return nil }

    if workflow.trigger != nil { return command }
    guard workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
          workflow.keyboardSequenceActivation == nil, workflow.importedKeyboardRoute == nil else { return nil }

    return command
  }

  mutating func setKeyboardPeek(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) throws {
    var command: Command.Application
    if let commandID {
      guard let editable = editableKeyboardPeek(at: address, commandID: commandID) else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
      }

      command = editable
    } else {
      try checkKeyboardPeekEligibility(at: address)
      command = .init(action: .peek, application: application)
    }
    guard Self.isKeyboardPeekTarget(application.bundleIdentifier) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardPeekTarget
    }
    guard modifiers.isSubset(of: Self.keyboardPeekModifiers) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardPeekModifiers
    }
    guard command.application != application || command.modifiers != modifiers || commandID == nil else { return }

    command.application = application
    command.modifiers = modifiers
    var edited = self
    try edited.editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
          throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
        }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .application(command),
        )
      } else {
        workflow.commands.append(.init(
          id: command.meta.id, name: command.meta.name, isEnabled: true, kind: "applicationCommand",
          content: .application(command),
        ))
        guard let chord = workflow.keyboardActivation else {
          throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
        }

        workflow.keyboardActivation = .init(
          keyCode: chord.keyCode, modifiers: chord.modifiers, bundleIdentifier: chord.bundleIdentifier,
          consumesInput: true,
        )
      }
    }
    let valid = commandID == nil ? edited.keyboardActivations().contains {
      $0.workflowID == address.workflowID && $0.peek?.meta.id == command.meta.id
    } : edited.editableKeyboardPeek(at: address, commandID: command.meta.id) != nil
    guard valid else { throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek }

    edited.requiresActivationReview = true
    self = edited
  }
}

public extension ConfigurationDocument.Workflow {
  var needsConsumingPeekShortcut: Bool {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard keyboardActivation == nil, enabled.count == 1, let row = enabled.first,
          row.kind == "applicationCommand",
          let peek = keyboardPeek else { return false }

    // Native Peek does not run through the workflow delay, notification, or output pipeline.
    return (peek.meta.delay ?? 0) == 0 && peek.meta.notification == nil && (peek.meta.variableName ?? "").isEmpty
  }
}
