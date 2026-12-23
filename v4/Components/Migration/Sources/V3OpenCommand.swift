import Commands

public enum V3OpenCommand {
  public static func convert(_ fields: [String: Any]) throws -> Command.Open? {
    guard let command = try decodeExact(Command.Open.self, fields: fields),
          !command.meta.id.isEmpty, !command.path.isEmpty, !command.path.utf8.contains(0),
          command.application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true
    else { return nil }

    // Variable references need the containing workflow; never resolve or normalize the path here.
    return command
  }
}
