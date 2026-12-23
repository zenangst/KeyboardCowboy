import Commands
import CoreFoundation
import Foundation

public enum V3WindowCommand {
  public static func focus(_ fields: [String: Any]) throws -> Command.WindowFocus? {
    try decodeExact(Command.WindowFocus.self, fields: fields)
  }

  public static func tiling(_ fields: [String: Any]) throws -> Command.WindowTiling? {
    guard let raw = fields["kind"] as? String, Command.WindowTiling.Kind(rawValue: raw) != nil else { return nil }

    return try decodeExact(Command.WindowTiling.self, fields: fields)
  }

  public static func management(_ fields: [String: Any]) throws -> Command.WindowManagement? {
    var fields = fields
    if let duration = fields.removeValue(forKey: "animationDuration") {
      guard let number = duration as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            number.compare(0) == .orderedSame else { return nil }
    }
    if var kind = fields["kind"] as? [String: Any] {
      for operation in ["move", "increaseSize"] {
        guard var parameters = kind[operation] as? [String: Any],
              parameters["padding"] == nil || parameters["padding"] is NSNull else { continue }

        parameters["padding"] = 0
        kind[operation] = parameters
      }
      fields["kind"] = kind
    }
    guard let command = try decodeExact(Command.WindowManagement.self, fields: fields),
          command.kind.isValid else { return nil }

    return command
  }

  public static func archivedManagement(from data: Data) throws -> Command.WindowManagement? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          envelope.count == 1, let fields = envelope["windowManagementCommand"] as? [String: Any] else { return nil }

    return try management(fields)
  }
}
