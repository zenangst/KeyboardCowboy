import Commands
import Foundation
import Migration

public extension ConfigurationFile {
  static func isValidAppleScriptPath(_ path: String) -> Bool {
    !path.utf8.contains(0) && path.lowercased().hasSuffix(".scpt") && (path.hasPrefix("/") || path.hasPrefix("~/"))
  }

  mutating func setAppleScriptFile(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, path: String,
  ) throws {
    guard Self.isValidAppleScriptPath(path) else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let workflow = try workflow(at: address)
    if let commandID {
      guard let index = Self.uniqueIndex(commandID, in: workflow.commands)
      else { throw ConfigurationWriter.SaveError.commandNotFound }

      let row = workflow.commands[index]
      guard let previous = row.editableAppleScriptPath, case var .script(command) = row.content
      else { throw ConfigurationWriter.SaveError.unsupportedSource }
      guard !previous.utf8.elementsEqual(path.utf8) else { return }

      command.source = .path(path)
      try editWorkflow(at: address) {
        $0.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        )
      }
    } else {
      guard !workflow.commands.contains(where: {
        $0.editableUIElementButton != nil || $0.editableButtonPredicate != nil
      })
      else { throw ConfigurationWriter.SaveError.unsupportedSource }

      let name = "Compiled AppleScript"
      let command = Command.Script(kind: .appleScript(variant: .regular), source: .path(path), meta: .init(name: name))
      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.id, name: name, isEnabled: true, kind: "scriptCommand", content: .script(command),
        ))
      }
    }
    requiresActivationReview = true
  }
}

public extension ConfigurationDocument.CommandRow {
  internal func migratedAppleScriptFile(standalone: Bool) -> Self? {
    guard legacyPayload != nil, keyboardScriptDigest == nil, let script = reviewedAppleScriptFile else { return nil }

    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind, content: .script(script),
      keyboardScriptDigest: standalone ? Self.scriptDigest(script) : nil,
    )
  }

  var editableAppleScriptPath: String? {
    guard legacyPayload == nil, let script = reviewedAppleScriptFile, case let .path(path) = script.source
    else { return nil }

    return path
  }

  var reviewedAppleScriptFile: Command.Script? {
    guard kind == "scriptCommand", !id.isEmpty, inlineShellRevision == nil else { return nil }
    guard let legacyPayload else {
      guard case let .script(command) = content, command.isSupportedAppleScriptFile, command.id == id
      else { return nil }

      return command
    }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let command = try? V3AppleScript.compiled(bytes), command.isSupportedAppleScriptFile,
          command.id == id, command.meta.isEnabled == (isEnabled ?? true), case let .path(path) = command.source
    else { return nil }

    switch content {
    case .unsupported: return command
    case let .script(saved) where saved == command:
      guard case let .path(current) = saved.source, current.utf8.elementsEqual(path.utf8) else { return nil }

      return saved
    default: return nil
    }
  }
}
