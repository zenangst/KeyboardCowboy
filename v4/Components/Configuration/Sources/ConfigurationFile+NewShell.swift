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
    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: command.meta.id, name: name, isEnabled: true, kind: "scriptCommand", content: .script(command),
        inlineShellRevision: UUID(),
      ))
    }
    // A previously approved workflow does not approve newly authored source.
    requiresActivationReview = true
  }
}
