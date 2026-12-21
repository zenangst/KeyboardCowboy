import ApplicationCatalog
import Commands
import Foundation

public extension ConfigurationFile {
  static let keyboardPeekModifiers: [Command.Application.Modifier] = [.onlyIfNotRunning, .waitForAppToLaunch]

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
    guard row.legacyPayload == nil, row.kind == nil || row.kind == "applicationCommand",
          row.isEffectivelyEnabled, case let .application(command) = row.content, command.action == .peek
    else { return nil }

    return keyboardActivations().first { $0.workflowID == address.workflowID }?.peek
  }

  mutating func setKeyboardPeek(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) throws {
    guard var command = editableKeyboardPeek(at: address, commandID: commandID) else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
    }
    guard Self.isKeyboardPeekTarget(application.bundleIdentifier) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardPeekTarget
    }
    guard modifiers.isSubset(of: Self.keyboardPeekModifiers) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardPeekModifiers
    }
    guard command.application != application || command.modifiers != modifiers else { return }

    command.application = application
    command.modifiers = modifiers
    try editWorkflow(at: address) { workflow in
      guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardPeek
      }

      let row = workflow.commands[index]
      workflow.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .application(command),
      )
    }
    requiresActivationReview = true
  }
}

public extension ConfigurationDocument.Workflow {
  var needsConsumingPeekShortcut: Bool {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard keyboardActivation == nil, enabled.count == 1, let row = enabled.first,
          row.kind == "applicationCommand", row.legacyPayload != nil,
          let peek = keyboardPeek else { return false }

    // Native Peek does not run through the workflow delay, notification, or output pipeline.
    return (peek.meta.delay ?? 0) == 0 && peek.meta.notification == nil && (peek.meta.variableName ?? "").isEmpty
  }
}
