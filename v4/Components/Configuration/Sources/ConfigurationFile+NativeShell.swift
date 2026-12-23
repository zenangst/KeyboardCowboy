import Commands
import CryptoKit
import Foundation

public extension ConfigurationDocument.CommandRow {
  /// Storage-only scripts can be edited, but are never executable literals or review proposals.
  var editableShellSource: (command: Command.Script, source: String)? {
    if let shell = editableLiteralInlineShell { return shell }
    guard legacyPayload == nil, !hasConflictingIdentity,
          case let .script(script) = content, script.kind == .shellScript,
          case let .inline(source) = script.source else { return nil }

    if script.shellExecution == .fileInterpreter {
      guard ConfigurationFile.isFileInterpreterSource(source, disabledStep: !script.meta.isEnabled) else { return nil }
    } else if isEnabled != false || script.shellExecution?.isTemplate != true { return nil }

    return (script, source)
  }
}

extension ConfigurationDocument.CommandRow {
  var requiresFileInterpreter: Bool {
    guard case let .script(script) = content else { return false }

    return script.shellExecution == .fileInterpreter
  }

  func migratedShell(allowEditedSingle: Bool = false) -> Self? {
    guard kind == "scriptCommand", let legacyPayload, let inlineShellRevision,
          case var .script(script) = content, script.meta.id == id, script.shellExecution == nil,
          var saved = Self.retainedLiteralInlineShell(legacyPayload),
          let source = script.literalInlineShellSource, let original = saved.literalInlineShellSource,
          preservesSavedNotification(script.meta, kind: "scriptCommand") else { return nil }

    if !source.utf8.elementsEqual(original.utf8) {
      guard allowEditedSingle, keyboardScriptDigest == nil,
            case .inline = saved.source, case .inline = script.source,
            Command.Script.legacyDirectInlineArguments(original) != nil else { return nil }

      // Mirror a native edit: only the archived invocation may regain direct execution.
      saved.shellExecution = .direct
      let digest = Self.scriptDigest(saved)
      saved.source = script.source
      saved.shellExecution = nil
      guard let digest, saved == script else { return nil }

      script.shellExecution = .shell
      return .init(
        id: id, name: name, isEnabled: isEnabled, kind: kind, content: .script(script),
        inlineShellRevision: inlineShellRevision, keyboardScriptDigest: digest,
      )
    }
    guard saved == script else { return nil }

    switch script.source {
    case .path: script.shellExecution = .executable
    case .inline:
      script.shellExecution = Command.Script.legacyDirectInlineArguments(source) == nil ? .shell : .direct
    }
    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind, content: .script(script),
      inlineShellRevision: inlineShellRevision, keyboardScriptDigest: Self.scriptDigest(script),
    )
  }

  static func scriptDigest(_ command: Command.Script) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let bytes = try? encoder.encode(command) else { return nil }

    return Data(SHA256.hash(data: bytes))
  }

  func editedInlineShell(_ script: Command.Script, source: String) -> Command.Script {
    var edited = script
    edited.source = .inline(source)
    guard script.shellExecution != nil else { return edited }

    // Only the exact original direct invocation may regain argv semantics after an edit.
    edited.shellExecution = .direct
    if keyboardScriptDigest == nil || keyboardScriptDigest != Self.scriptDigest(edited) {
      edited.shellExecution = .shell
    }
    return edited
  }

  var pinnedShell: Command.Script? {
    guard let keyboardScriptDigest, let command = nativeShell,
          keyboardScriptDigest == Self.scriptDigest(command) else { return nil }

    return command
  }

  var nativeShell: Command.Script? {
    guard legacyPayload == nil, inlineShellRevision != nil, !hasConflictingIdentity,
          let shell = editableLiteralInlineShell, shell.command.shellExecution != nil else { return nil }

    return shell.command
  }
}
