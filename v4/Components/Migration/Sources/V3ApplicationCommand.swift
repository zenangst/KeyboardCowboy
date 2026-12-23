import Commands
import Foundation

public enum V3ApplicationCommand {
  public static func convert(_ fields: [String: Any]) throws -> Command.Application? {
    var fields = fields
    if var app = fields["application"] as? [String: Any], app["displayName"] == nil,
       let path = app["path"] as? String {
      app["displayName"] = FileManager.default.displayName(atPath: path)
      fields["application"] = app
    }
    if let names = fields["modifiers"] as? [String] {
      // Match the existing explicit retirement of the Stage Manager option.
      let modifiers = names.filter { $0 != "addToStage" }
      if modifiers.isEmpty {
        fields.removeValue(forKey: "modifiers")
      } else {
        fields["modifiers"] = modifiers.sorted()
      }
    }
    guard let command = try decodeExact(Command.Application.self, fields: fields),
          !command.meta.id.isEmpty else { return nil }

    return command
  }

  public static func archivedApplication(from data: Data) throws -> Command.Application? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          envelope.count == 1, let fields = envelope["applicationCommand"] as? [String: Any] else { return nil }

    return try convert(fields)
  }
}
