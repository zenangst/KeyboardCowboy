import Commands
import Foundation

public struct V3KeyboardPanel: Codable, Sendable {
  public struct Macro: Codable, Sendable {
    public enum Kind: Codable, Sendable { case record, remove }
    public let id: String
    public let kind: Kind
  }

  public enum Kind: Codable, Sendable {
    case macro(action: Macro)
    case windowSwitcher
  }

  public let kind: Kind
  public let meta: Command.Metadata

  public static func convert(_ data: Data) throws -> Self? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          let fields = envelope["builtInCommand"] as? [String: Any],
          let kinds = fields["kind"] as? [String: Any], kinds["macro"] != nil || kinds["windowSwitcher"] != nil,
          let panel = try decodeExact(Self.self, fields: fields), !panel.meta.id.isEmpty,
          panel.meta.delay == nil, panel.meta.notification == nil, panel.meta.variableName == nil else { return nil }

    if case let .macro(action) = panel.kind, action.id.isEmpty { return nil }
    return panel
  }
}
