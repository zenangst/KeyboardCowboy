import Commands

public enum V3MouseCommand {
  public static func convert(_ fields: [String: Any]) throws -> Command.Mouse? {
    guard let command = try decodeExact(Command.Mouse.self, fields: fields),
          !command.meta.id.isEmpty else { return nil }

    return command
  }
}
