import Commands
import Foundation

public enum V3AppleScript {
  public static func outputJXA(_ data: Data, variable: String) throws -> Command.Script? {
    guard let command = try decode(data, normalizeKind: false, variant: .jxa), command.meta.isEnabled,
          case let .inline(source) = command.source, !source.utf8.contains(0),
          Command.ContextVariable.referenced(in: source).isEmpty,
          let reference = source.firstMatch(of: /\$([A-Za-z_][A-Za-z0-9_]*)/),
          reference.1 == variable, source.utf8.count(where: { $0 == 36 }) == 1 else { return nil }

    return command
  }

  public static func compiled(_ data: Data) throws -> Command.Script? {
    guard let command = try decode(data, normalizeKind: false, variant: .regular),
          case .path = command.source else { return nil }

    return command
  }

  public static func inline(_ data: Data, variant: Command.Script.Variant = .regular) throws -> Command.Script? {
    guard let command = try decode(data, normalizeKind: variant == .regular, variant: variant),
          case let .inline(source) = command.source,
          // v3 interpolates runtime values before JXA execution. Native consent covers literal source only.
          variant != .jxa || !source.contains("$"),
          !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !source.utf8.contains(0) else { return nil }

    return command
  }

  private static func decode(
    _ data: Data, normalizeKind: Bool, variant: Command.Script.Variant,
  ) throws -> Command.Script? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          var fields = envelope["scriptCommand"] as? [String: Any], fields["shellExecution"] == nil else { return nil }

    if normalizeKind, fields["kind"] as? String == "scpt" {
      fields["kind"] = ["appleScript": ["variant": ["regular": [String: String]()]]]
    }
    guard let command = try decodeExact(Command.Script.self, fields: fields),
          command.kind == .appleScript(variant: variant), !command.id.isEmpty else { return nil }

    return command
  }
}
