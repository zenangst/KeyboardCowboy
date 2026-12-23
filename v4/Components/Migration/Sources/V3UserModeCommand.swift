import Commands
import Foundation

public struct V3UserModeCommand: Sendable {
  public let action: String
  public let modeID: String
  public let metadata: Command.Metadata

  public static func convert(_ bytes: Data, modeIDs: Set<String>) throws -> Self? {
    try decode(bytes, accepting: modeIDs.contains)
  }

  public static func isMissingDisabledExit(_ bytes: Data, commandID: String, modeIDs: Set<String>) throws -> Bool {
    guard let saved = try decode(bytes, accepting: { !$0.isEmpty && !modeIDs.contains($0) }) else { return false }

    return saved.action == "disable" && saved.metadata.id == commandID && !saved.metadata.isEnabled
  }

  private static func decode(_ bytes: Data, accepting: (String) -> Bool) throws -> Self? {
    guard let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], envelope.count == 1,
          let fields = envelope["builtInCommand"] as? [String: Any], fields.count == 2,
          let kind = fields["kind"] as? [String: Any], kind.count == 1,
          let command = kind["userMode"] as? [String: Any], command.count == 2,
          let action = command["action"] as? String, ["enable", "disable", "toggle"].contains(action),
          let mode = command["mode"] as? [String: Any], mode.count == 3,
          let id = mode["id"] as? String, accepting(id), mode["name"] is String,
          let enabled = mode["isEnabled"] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID(),
          var meta = fields["meta"] as? [String: Any] else { return nil }

    // The owning configuration supplies the current name. Saved flags never start a session.
    for key in ["notification", "delay", "variableName"] where meta[key] is NSNull { meta[key] = nil }
    guard let metadata = try decodeExact(Command.Metadata.self, fields: meta), !metadata.id.isEmpty,
          metadata.delay.map({ $0 >= 0 && $0 < Double(Int64.max) }) ?? true else { return nil }

    return .init(action: action, modeID: id, metadata: metadata)
  }
}
