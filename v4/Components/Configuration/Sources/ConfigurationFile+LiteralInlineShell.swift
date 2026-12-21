import Commands
import CryptoKit
import Foundation

extension ConfigurationReader {
  /// Reparse archived command shapes that now have an exact native representation.
  static func reparseRetainedCommands(in source: Data) throws -> Data? {
    typealias Scanner = ConfigurationWriter.LegacyJSONSource
    guard let bytes = Scanner.utf8Data(source),
          Scanner.hasUniqueObjectKeys(in: bytes) else { return nil }

    var scanner = Scanner(bytes)
    guard let root = scanner.root() else { return nil }

    func children(_ parent: Range<Int>, _ key: String) -> [Range<Int>] {
      guard let array = scanner.object(in: parent)?[key] else { return [] }

      return scanner.array(in: array) ?? []
    }

    let decoder = JSONDecoder()
    let encoder = JSONEncoder()
    let documentDigest = Data(SHA256.hash(data: bytes))
    var edits: [(Range<Int>, Data)] = []
    for config in children(root, "configurations") {
      for group in children(config, "groups") {
        for workflow in children(group, "workflows") {
          for range in children(workflow, "commands") {
            guard let fields = scanner.object(in: range),
                  Set(fields.keys).isSubset(of: ["content", "id", "isEnabled", "kind", "legacyPayload", "name"]),
                  let content = fields["content"],
                  let kinds = scanner.object(in: content), kinds.count == 1,
                  let opaque = kinds["unsupported"], scanner.object(in: opaque)?.isEmpty == true,
                  let row = try? decoder.decode(ConfigurationDocument.CommandRow.self, from: bytes.subdata(in: range))
            else { continue }

            if let value = try retainedContent(row, range: range, documentDigest: documentDigest, encoder: encoder) {
              edits.append((content, value))
            }
          }
        }
      }
    }
    guard !edits.isEmpty else { return nil }

    var updated = bytes
    for (range, value) in edits.reversed() {
      updated.replaceSubrange(range, with: value)
    }
    return updated
  }

  private static func retainedContent(
    _ row: ConfigurationDocument.CommandRow, range: Range<Int>, documentDigest: Data, encoder: JSONEncoder,
  ) throws -> Data? {
    if let command = retainedUIElement(row) {
      return try encoder.encode(ConfigurationDocument.CommandRow.Content.uiElement(command))
    }
    if let command = row.reviewedAppleScriptFile {
      return try encoder.encode(ConfigurationDocument.CommandRow.Content.script(command))
    }
    guard row.kind == "scriptCommand", let shell = row.editableLiteralInlineShell,
          shell.command.meta.notification != nil || shell.command.source == .path(shell.source) ||
          !Command.ContextVariable.referenced(inShell: shell.source).isEmpty
    else { return nil }

    let command = shell.command
    // Both processes must derive the same unapproved identity until the next normal save persists it.
    let digest = SHA256.hash(data: documentDigest + Data("retained-capsule-shell/\(range.lowerBound)".utf8))
    let identity = Array(digest.prefix(16))
    let revision = UUID(uuid: (
      identity[0], identity[1], identity[2], identity[3], identity[4], identity[5], identity[6], identity[7],
      identity[8], identity[9], identity[10], identity[11], identity[12], identity[13], identity[14],
      identity[15],
    ))
    var value = try encoder.encode(ConfigurationDocument.CommandRow.Content.script(command))
    value.append(contentsOf: ",\"inlineShellRevision\":\"\(revision.uuidString)\"".utf8)
    return value
  }

  static func retainedUIElement(
    _ row: ConfigurationDocument.CommandRow,
    role: Command.UIElement.Role = .wildcard,
  ) -> Command.UIElement? {
    guard row.kind == "uiElementCommand", let payload = row.legacyPayload else { return nil }

    let bytes = Data(payload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let envelope = try? jsonObject(bytes) as? [String: [String: Any]], envelope.count == 1,
          let fields = envelope["uiElementCommand"], Set(fields.keys) == ["meta", "predicates"],
          let meta = fields["meta"] as? [String: Any], Set(meta.keys).isSubset(of: [
            "id",
            "name",
            "enabled",
            "delay",
            "notification",
            "variableName",
          ]),
          let predicates = fields["predicates"] as? [[String: Any]], predicates.count == 1,
          Set(predicates[0].keys) == ["id", "kind", "compare", "properties", "value"],
          case let .uiElement(command) = parseCommandContent(kind: "uiElementCommand", payload: fields),
          command.role == role, command.meta.id == row.id, command.meta.isEnabled == (row.isEnabled ?? true)
    else { return nil }

    return command
  }
}

public extension ConfigurationFile {
  static func isValidLiteralInlineShellSource(_ source: String) -> Bool {
    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !source.utf8.contains(0),
          Command.ContextVariable.referenced(inShell: source).allSatisfy(\.usesDocument), !source.contains("$LAST_KEY")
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
    guard !id.isEmpty, kind == nil || kind == "scriptCommand" else { return nil }

    let archived = legacyPayload.flatMap(Self.retainedLiteralInlineShell)
    let command: Command.Script
    switch content {
    case let .script(script) where legacyPayload == nil || archived != nil:
      command = script
    case .unsupported where inlineShellRevision == nil:
      // Older imports archived scripts before the service could present their notifications.
      guard let archived, archived.meta.id == id,
            archived.meta.isEnabled == (isEnabled ?? true) else { return nil }

      command = archived
    default: return nil
    }
    guard let source = command.literalInlineShellSource else { return nil }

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
          let value = source["inline"] ?? source["path"], value.count == 1, value["_0"] != nil,
          let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"]),
          meta["notification"] == nil || meta["notification"] is NSNull ||
          (meta["notification"] as? String).flatMap(Command.Notification.init(rawValue:)) != nil,
          let command = try? JSONDecoder().decode([String: Command.Script].self, from: bytes)["scriptCommand"],
          let literal = command.literalInlineShellSource,
          // Legacy selection and clipboard placeholders remain opaque even inside shell quotes.
          literal.firstMatch(of: /\$(SELECTED_TEXT|PASTEBOARD)(?![A-Za-z0-9_])/) == nil
    else { return nil }

    return command
  }
}

extension Command.Script {
  var literalInlineShellSource: String? {
    let source: String
    switch self.source {
    case let .inline(text): source = text
    case let .path(path):
      guard Self.isAbsoluteExecutablePath(path) else { return nil }

      source = path
    }
    guard kind == .shellScript,
          ConfigurationFile.isValidLiteralInlineShellSource(source),
          !meta.id.isEmpty, meta.variableName != "",
          meta.delay.map({ $0 >= 0 && $0 < Double(Int64.max) }) ?? true
    else { return nil }

    return source
  }
}
