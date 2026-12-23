import Commands
import CryptoKit
import Foundation

public extension ConfigurationDocument.CommandRow {
  /// A disabled template can be edited, but is never an executable literal or a review proposal.
  var editableShellSource: (command: Command.Script, source: String)? {
    if let shell = editableLiteralInlineShell { return shell }
    guard legacyPayload == nil, !hasConflictingIdentity, isEnabled == false,
          case let .script(script) = content, script.kind == .shellScript,
          script.shellExecution == .selectionTemplate, case let .inline(source) = script.source else { return nil }

    return (script, source)
  }
}

extension ConfigurationDocument.CommandRow {
  var migratedShell: Self? {
    guard kind == "scriptCommand", let legacyPayload, let inlineShellRevision,
          case var .script(script) = content, script.meta.id == id, script.shellExecution == nil,
          let saved = Self.retainedLiteralInlineShell(legacyPayload), saved == script,
          let source = script.literalInlineShellSource, let original = saved.literalInlineShellSource,
          source.utf8.elementsEqual(original.utf8),
          preservesSavedNotification(script.meta, kind: "scriptCommand") else { return nil }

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
