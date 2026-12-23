import Commands
import Foundation

public enum V3ShellCommand {
  public static func selectionProducer(_ bytes: Data) throws -> Command.Script? {
    guard let script = try decode(bytes, selectionTemplate: true), script.meta.isEnabled,
          case let .inline(source) = script.source, !source.utf8.contains(0),
          !source.replacingOccurrences(of: "$SELECTED_TEXT", with: "").contains("$"),
          let fields = try JSONSerialization.jsonObject(with: bytes) as? [String: [String: Any]],
          let body = fields["scriptCommand"], try decodeExact(Command.Script.self, fields: body) != nil
    else { return nil }

    return script
  }

  public static func convert(_ bytes: Data) throws -> Command.Script? {
    guard let script = try decode(bytes, selectionTemplate: false) else { return nil }

    if case let .inline(source) = script.source, source.contains("$LAST_KEY") { return nil }
    return script
  }

  public static func disabledLastKeyTemplate(_ bytes: Data) throws -> Command.Script? {
    guard var script = try decode(bytes, selectionTemplate: false), !script.meta.isEnabled,
          case let .inline(source) = script.source,
          source.contains("$LAST_KEY"), source.firstMatch(of: /\$LAST_KEY[A-Za-z0-9_]/) == nil else { return nil }

    script.shellExecution = .lastKeyTemplate
    return script
  }

  public static func disabledSelectionTemplate(_ bytes: Data) throws -> Command.Script? {
    guard var script = try decode(bytes, selectionTemplate: true), !script.meta.isEnabled,
          case let .inline(source) = script.source, !source.contains("$LAST_KEY") else { return nil }

    script.shellExecution = .selectionTemplate
    return script
  }

  private static func decode(_ bytes: Data, selectionTemplate: Bool) throws -> Command.Script? {
    guard let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: [String: Any]],
          envelope.count == 1, let fields = envelope["scriptCommand"],
          Set(fields.keys) == ["kind", "source", "meta"] else { return nil }

    let kind = fields["kind"] as? [String: [String: Any]]
    guard fields["kind"] as? String == "sh" || (kind?.count == 1 && kind?["shellScript"]?.isEmpty == true),
          let source = fields["source"] as? [String: [String: String]], source.count == 1,
          let value = source["inline"] ?? source["path"], value.count == 1, let literal = value["_0"],
          let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"]),
          meta["notification"] == nil || meta["notification"] is NSNull ||
          (meta["notification"] as? String).flatMap(Command.Notification.init(rawValue:)) != nil,
          // V3 substitutes substrings before shell parsing, including quoted and suffixed references.
          !literal.contains("$PASTEBOARD"), literal.contains("$SELECTED_TEXT") == selectionTemplate,
          literal.firstMatch(of: /\$SELECTED_TEXT[A-Za-z0-9_]/) == nil,
          let script = try JSONDecoder().decode([String: Command.Script].self, from: bytes)["scriptCommand"]
    else { return nil }

    return script
  }
}
