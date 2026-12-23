import Commands
import Foundation

public struct V3ShortcutCommand {
  private let targets: [String: Set<UUID>]

  public init(catalog: [(name: String, id: UUID)]) {
    targets = Dictionary(grouping: catalog, by: \.name).mapValues { Set($0.map(\.id)) }
  }

  public static func archivedShortcut(_ source: String) throws -> Command.Shortcut? {
    try JSONDecoder().decode([String: Command.Shortcut].self, from: Data(source.utf8))["runShortcut"]
  }

  public static func convert(_ fields: [String: Any]) throws -> Command.Shortcut? {
    guard let command = try decodeExact(Command.Shortcut.self, fields: fields),
          !command.meta.id.isEmpty, command.isValid else { return nil }

    return command
  }

  public func resolve(_ command: Command.Shortcut) -> Command.Shortcut {
    let name = command.shortcutIdentifier
    guard UUID(uuidString: name) == nil, let ids = targets[name], ids.count == 1,
          let id = ids.first else { return command }

    return .init(shortcutIdentifier: id.uuidString, meta: command.meta)
  }
}
