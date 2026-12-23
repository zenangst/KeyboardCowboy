import Commands

public struct V3RepeatLastCommand: Codable, Sendable {
  private enum Kind: Codable { case repeatLastWorkflow }

  private let kind: Kind
  public let meta: Command.Metadata

  public static func convert(_ fields: [String: Any]) throws -> Command.Metadata? {
    guard let kinds = fields["kind"] as? [String: Any], kinds.count == 1,
          let options = kinds["repeatLastWorkflow"] as? [String: Any], options.isEmpty,
          let command = try decodeExact(Self.self, fields: fields), !command.meta.id.isEmpty else { return nil }

    return command.meta
  }
}
