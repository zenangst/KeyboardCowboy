import Commands
import CryptoKit
import FileSystem
import Foundation
import KeyCodeSystem
import ScriptingFeature

public extension ConfigurationFile {
  /// Initialize an eligible row's identity or replace its source. This never grants consent.
  mutating func setLiteralInlineShellSource(
    _ source: String, commandID: String, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try workflow(at: address)
    guard Self.isValidLiteralInlineShellSource(source),
          let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let shell = workflow.commands[index].editableLiteralInlineShell
    else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let row = workflow.commands[index]
    guard row.inlineShellRevision == nil || !source.utf8.elementsEqual(shell.source.utf8) else { return }

    var command = shell.command
    switch command.source {
    case .inline: command.source = .inline(source)
    case .path:
      guard Command.Script.isAbsoluteExecutablePath(source)
      else { throw ConfigurationWriter.SaveError.unsupportedSource }

      command.source = .path(source)
    }
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        legacyPayload: row.legacyPayload, inlineShellRevision: UUID(),
      )
    }
  }
}
