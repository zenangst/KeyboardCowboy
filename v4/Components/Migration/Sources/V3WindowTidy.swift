import Commands
import Foundation

public struct V3WindowTidy: Codable {
  private struct Plan: Codable {
    let id: String
    let rules: [Command.WindowTidy.Rule]
  }

  private enum Kind: Codable { case tidy(command: Plan) }
  private let kind: Kind
  private let meta: Command.Metadata

  public static func convertArchived(_ source: Data) throws -> Command.WindowTidy? {
    guard let envelope = try JSONSerialization.jsonObject(with: source) as? [String: Any], envelope.count == 1,
          let fields = envelope["bundledCommand"] as? [String: Any] else { return nil }

    return try convert(fields)
  }

  public static func convert(_ fields: [String: Any]) throws -> Command.WindowTidy? {
    guard let kinds = fields["kind"] as? [String: Any], kinds["tidy"] != nil,
          let saved = try decodeExact(Self.self, fields: fields),
          case let .tidy(plan) = saved.kind, !plan.id.isEmpty, !saved.meta.id.isEmpty,
          plan.rules.allSatisfy(\.isValid) else { return nil }

    return .init(planID: plan.id, rules: plan.rules, meta: saved.meta)
  }
}
