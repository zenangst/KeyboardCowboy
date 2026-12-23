import Commands
import Foundation

public enum V3MenuBarCommand {
  public static func convert(_ fields: [String: Any]) throws -> Command.MenuBar? {
    guard let command = try decodeExact(Command.MenuBar.self, fields: fields),
          !command.meta.id.isEmpty, command.isSupportedSavedMenuPath else { return nil }

    return command
  }
}
