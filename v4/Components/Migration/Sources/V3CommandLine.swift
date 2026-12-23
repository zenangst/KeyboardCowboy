import Commands
import Foundation

public struct V3CommandLine: Sendable {
  public let argument: String
  public let meta: Command.Metadata

  private struct Archived: Codable {
    let kind: Kind
    let meta: Command.Metadata
  }

  private struct Kind: Codable {
    let commandLine: CommandLine
  }

  private struct CommandLine: Codable {
    let action: Action
  }

  private struct Action: Codable {
    let argument: Argument
  }

  private struct Argument: Codable {
    let contents: String
  }

  public static func convert(_ data: Data) throws -> Self? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          envelope.count == 1, let fields = envelope["builtInCommand"] as? [String: Any],
          let kinds = fields["kind"] as? [String: Any], kinds.count == 1, kinds["commandLine"] != nil,
          let command = try decodeExact(Archived.self, fields: fields), !command.meta.id.isEmpty,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil else {
      return nil
    }

    return Self(argument: command.kind.commandLine.action.argument.contents, meta: command.meta)
  }
}
