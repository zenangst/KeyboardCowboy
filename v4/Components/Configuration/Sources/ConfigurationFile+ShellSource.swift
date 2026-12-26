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
    if row.requiresFileInterpreter {
      let disabledStep = !shell.command.meta.isEnabled
      guard !workflow.isEnabled || (disabledStep && row.isEnabled == false),
            Self.isFileInterpreterSource(source, disabledStep: disabledStep) else {
        throw ConfigurationWriter.SaveError.unsupportedSource
      }

      var command = shell.command
      command.source = .inline(source)
      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        )
      }
      return
    }
    let template = shell.command.shellExecution?.isTemplate == true
    guard template ? Self.isValidShellTemplateEdit(source) : Self.isValidLiteralInlineShellSource(source) else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    if row.inlineShellRevision != nil || shell.command.shellExecution != nil,
       source.utf8.elementsEqual(shell.source.utf8) { return }

    var command = shell.command
    switch command.source {
    case .inline:
      if template, let kind = Self.templateKind(source) {
        command.source = .inline(source)
        command.shellExecution = kind
      } else {
        command = row.editedInlineShell(command, source: source)
      }
    case .path:
      guard Command.Script.isAbsoluteExecutablePath(source)
      else { throw ConfigurationWriter.SaveError.unsupportedSource }

      command.source = .path(source)
    }
    let rePin = schemaVersion == 1 && row.pinnedShell?.shellExecution == .shell &&
      (workflow.importedKeyboardRoute != nil || workflow.hasSingleLegacyChord)
    let digest = rePin
      ? ConfigurationDocument.CommandRow.scriptDigest(command) : row.keyboardScriptDigest
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        legacyPayload: row.legacyPayload, inlineShellRevision: UUID(), keyboardScriptDigest: digest,
      )
    }
  }

  static func isFileInterpreterSource(_ source: String, disabledStep: Bool = false) -> Bool {
    guard !source.utf8.contains(0) else { return false }

    if disabledStep { return source.hasPrefix("#!/opt/homebrew/bin/fish\n") }
    return (source.hasPrefix("#!/usr/bin/env python3\n") || source.hasPrefix("#!/usr/bin/env -S uv run --script\n"))
      && !source.contains("$")
  }

  static func isValidShellTemplateEdit(_ source: String) -> Bool {
    source.contains("$SELECTED_TEXT") || source.contains("$LAST_KEY")
      ? templateKind(source) != nil : isValidLiteralInlineShellSource(source)
  }

  internal static func templateKind(_ source: String) -> Command.Script.ShellExecution? {
    if isSelectionTemplate(source) { return .selectionTemplate }
    guard !source.contains("$SELECTED_TEXT"), !source.contains("$PASTEBOARD"),
          source.firstMatch(of: /\$LAST_KEY(?![A-Za-z0-9_])/) != nil,
          isValidLiteralInlineShellSource(source.replacing(/\$LAST_KEY(?![A-Za-z0-9_])/, with: "key"))
    else { return nil }

    return .lastKeyTemplate
  }

  internal static func isSelectionTemplate(_ source: String) -> Bool {
    source.contains("$SELECTED_TEXT") && !source.contains("$PASTEBOARD") &&
      source.firstMatch(of: /\$SELECTED_TEXT[A-Za-z0-9_]/) == nil &&
      isValidLiteralInlineShellSource(source.replacingOccurrences(of: "$SELECTED_TEXT", with: "selection"))
  }
}
