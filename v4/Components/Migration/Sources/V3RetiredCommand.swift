import Foundation

public enum V3RetiredCommand {
  case appFocus, workspace

  private static func kinds(_ source: String, exact: Bool) -> [String: Any]? {
    guard let envelope = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any],
          !exact || envelope.count == 1, let bundled = envelope["bundledCommand"] as? [String: Any],
          let kind = bundled["kind"] as? [String: Any], !exact || kind.count == 1 else { return nil }

    return kind
  }

  public init?(source: String) {
    switch Self.kinds(source, exact: true)?.keys.first {
    case "appFocus": self = .appFocus
    case "workspace", "activatePreviousWorkspace", "assignToWorkspace", "moveToWorkspace",
         "assignWorkspace", "moveWorkspace": self = .workspace
    default: return nil
    }
  }

  /// Even an incomplete workspace reserves the root. Only absence permits checking the next command.
  public static func reservedToggleModifiers(in source: String) -> [String]? {
    guard let value = kinds(source, exact: false)?["workspace"] else { return nil }
    guard let body = value as? [String: Any], let command = body["command"] as? [String: Any],
          let modifiers = command["appToggleModifiers"] as? [String] else { return [] }

    return modifiers
  }
}
