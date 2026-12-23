import Commands

public struct V3SystemCommand: Codable, Sendable {
  public let kind: String
  public let meta: Command.Metadata

  public static func convert(_ fields: [String: Any]) throws -> Self? {
    guard fields["kind"] is String, let command = try decodeExact(Self.self, fields: fields),
          !command.meta.id.isEmpty else { return nil }

    return command
  }
}
