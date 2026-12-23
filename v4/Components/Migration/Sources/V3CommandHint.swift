import Foundation

/// Presentation only. A recognizable tag is not evidence that the command can be converted or run.
public enum V3CommandHint: Sendable {
  case hideAllApps, windowSwitcher, commandLine, userMode, recordMacro, removeMacro

  public static func classify(_ source: String) -> Self? {
    typealias Fields = [String: Any]
    guard let envelope = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? Fields else { return nil }

    if let system = envelope["systemCommand"] as? Fields, system["kind"] as? String == "hideAllApps" {
      return .hideAllApps
    }
    guard let builtin = envelope["builtInCommand"] as? Fields, let kind = builtin["kind"] as? Fields
    else { return nil }

    if kind["windowSwitcher"] != nil { return .windowSwitcher }
    if kind["commandLine"] != nil { return .commandLine }
    if kind["userMode"] != nil { return .userMode }
    guard let macro = kind["macro"] as? Fields, let action = macro["action"] as? Fields,
          let type = action["kind"] as? Fields else { return nil }

    if type["record"] != nil { return .recordMacro }
    if type["remove"] != nil { return .removeMacro }
    return nil
  }
}
