import Commands
import Foundation

public enum V3TextCommand {
  public static func convert(_ fields: [String: Any]) throws -> Command.Text? {
    guard fields.count == 1, let kind = fields["kind"] as? [String: Any], kind.count == 1,
          let insert = kind["insertText"] as? [String: Any], insert.count == 1,
          var values = insert["_0"] as? [String: Any] else { return nil }

    // Older writers omitted these two defaults. Never collapse duplicate submission actions.
    if values["mode"] == nil { values["mode"] = Command.Text.Insertion.Mode.instant.rawValue }
    if values["actions"] == nil { values["actions"] = [String]() }
    guard let insertion = try decodeExact(Command.Text.Insertion.self, fields: values),
          !insertion.meta.id.isEmpty, insertion.isValid else { return nil }

    return .init(kind: .insertText(insertion))
  }

  public static func archivedText(from data: Data) throws -> Command.Text? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          envelope.count == 1, let fields = envelope["textCommand"] as? [String: Any] else { return nil }

    return try convert(fields)
  }
}
