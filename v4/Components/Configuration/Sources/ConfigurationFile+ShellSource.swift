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
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let shell = workflow.commands[index].editableShellSource
    else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let row = workflow.commands[index]
    let template = shell.command.shellExecution == .selectionTemplate
    guard template ? Self.isValidSelectionTemplateEdit(source) : Self.isValidLiteralInlineShellSource(source) else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    if row.inlineShellRevision != nil || shell.command.shellExecution != nil,
       source.utf8.elementsEqual(shell.source.utf8) { return }

    var command = shell.command
    switch command.source {
    case .inline:
      if template, Self.isSelectionTemplate(source) {
        command.source = .inline(source)
      } else {
        command = row.editedInlineShell(command, source: source)
      }
    case .path:
      guard Command.Script.isAbsoluteExecutablePath(source)
      else { throw ConfigurationWriter.SaveError.unsupportedSource }

      command.source = .path(source)
    }
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        legacyPayload: row.legacyPayload, inlineShellRevision: UUID(), keyboardScriptDigest: row.keyboardScriptDigest,
      )
    }
  }

  static func isValidSelectionTemplateEdit(_ source: String) -> Bool {
    source.contains("$SELECTED_TEXT") ? isSelectionTemplate(source) : isValidLiteralInlineShellSource(source)
  }

  internal static func isSelectionTemplate(_ source: String) -> Bool {
    source.firstMatch(of: /\$SELECTED_TEXT(?![A-Za-z0-9_])/) != nil &&
      isValidLiteralInlineShellSource(source.replacingOccurrences(of: "$SELECTED_TEXT", with: "selection"))
  }
}
