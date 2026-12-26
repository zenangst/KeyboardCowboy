import Commands
import Foundation

public extension ConfigurationFile {
  mutating func appendInlineShell(_ source: String, at address: ConfigurationWriter.WorkflowAddress) throws {
    try appendShell(source, executable: false, at: address)
  }

  mutating func appendShell(
    _ source: String, executable: Bool, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    guard Self.isValidLiteralInlineShellSource(source), !executable || Command.Script.isAbsoluteExecutablePath(source)
    else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    let workflow = try workflow(at: address)
    let row = workflow.commands.count == 1 ? workflow.commands.first : nil
    if let row, row.isEffectivelyEnabled, case let .uiElement(command) = row.content, command.isValid {
      throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
    }

    let name = executable ? "Executable File" : "Inline Shell Script"
    var command = Command.Script(
      kind: .shellScript, source: executable ? .path(source) : .inline(source), meta: .init(name: name),
    )
    command.shellExecution = executable ? .executable : .shell
    let keyboardPin = schemaVersion == 1 && workflow.trigger != nil &&
      (workflow.importedKeyboardRoute != nil || (!executable && workflow.hasSingleLegacyChord))
    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: command.meta.id, name: name, isEnabled: true, kind: "scriptCommand", content: .script(command),
        inlineShellRevision: UUID(),
        keyboardScriptDigest: keyboardPin ? ConfigurationDocument.CommandRow.scriptDigest(command) : nil,
      ))
    }
    // A previously approved workflow does not approve newly authored source.
    requiresActivationReview = true
  }

  mutating func replaceWindowFocusWithInlineShell(
    _ source: String, commandID: String, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    guard Self.isValidLiteralInlineShellSource(source) else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    let workflow = try workflow(at: address)
    guard schemaVersion == 1, workflow.trigger != nil, workflow.importedKeyboardRoute != nil,
          workflow.commands.count == 1, let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let focus = workflow.commands[index].editableWindowFocus else {
      throw ConfigurationWriter.SaveError.unsupportedWindowFocus
    }

    let row = workflow.commands[index]
    var command = Command.Script(
      kind: .shellScript,
      source: .inline(source),
      meta: .init(id: row.id, name: row.name, isEnabled: focus.meta.isEnabled),
    )
    command.shellExecution = .shell
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: "scriptCommand", content: .script(command),
        inlineShellRevision: UUID(), keyboardScriptDigest: ConfigurationDocument.CommandRow.scriptDigest(command),
      )
    }
    requiresActivationReview = true
  }
}

extension ConfigurationDocument.Workflow {
  var hasSingleLegacyChord: Bool {
    trigger != nil && (try? resolvedKeyboardBinding())?.shortcuts.count == 1
  }
}
