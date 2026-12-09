import Commands
import Foundation

public extension ConfigurationFile {
  static func isValidLiteralInlineShellSource(_ source: String) -> Bool {
    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !source.utf8.contains(0),
          Command.ContextVariable.referenced(in: source).isEmpty, !source.contains("$LAST_KEY")
    else { return false }
    guard source.hasPrefix("#!"), let firstLine = source.split(separator: "\n").first else { return true }

    // The inline runner honors shebangs, so require an actual shell instead of routing to another interpreter.
    let interpreter = firstLine.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
    let words = interpreter.split(separator: " ")
    switch words {
    case ["/bin/sh"], ["/bin/bash"], ["/bin/zsh"], ["/bin/ksh"],
         ["/usr/bin/env", "sh"], ["/usr/bin/env", "bash"], ["/usr/bin/env", "zsh"], ["/usr/bin/env", "ksh"]:
      return true
    default: return false
    }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableLiteralInlineShell: (command: Command.Script, source: String)? {
    guard !id.isEmpty, kind == nil || kind == "scriptCommand",
          case let .script(command) = content, let source = command.literalInlineShellSource,
          legacyPayload.map({ Self.retainedLiteralInlineShell($0) != nil }) ?? true
    else { return nil }

    return (command, source)
  }

  /// Decode only the v3 shell envelope we can preserve. Codable alone would ignore extra fields.
  internal static func retainedLiteralInlineShell(_ payload: LegacyJSON) -> Command.Script? {
    let bytes = Data(payload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let envelope = try? JSONSerialization.jsonObject(with: bytes) as? [String: [String: Any]],
          envelope.count == 1, let fields = envelope["scriptCommand"],
          Set(fields.keys) == ["kind", "source", "meta"]
    else { return nil }

    let kind = fields["kind"] as? [String: [String: Any]]
    guard fields["kind"] as? String == "sh" || (kind?.count == 1 && kind?["shellScript"]?.isEmpty == true),
          let source = fields["source"] as? [String: [String: String]], source.count == 1,
          let inline = source["inline"], inline.count == 1, inline["_0"] != nil,
          let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"]),
          meta["notification"] == nil || meta["notification"] is NSNull,
          let command = try? JSONDecoder().decode([String: Command.Script].self, from: bytes)["scriptCommand"],
          command.literalInlineShellSource != nil
    else { return nil }

    return command
  }
}

extension Command.Script {
  var literalInlineShellSource: String? {
    // Saved runs support delays and output variables, but have no command notification presenter.
    guard kind == .shellScript, case let .inline(source) = source,
          ConfigurationFile.isValidLiteralInlineShellSource(source),
          !meta.id.isEmpty, meta.notification == nil, meta.variableName != "",
          meta.delay.map({ $0 >= 0 && $0 < Double(Int64.max) }) ?? true
    else { return nil }

    return source
  }
}
