import Commands
import Foundation

public extension ConfigurationFile.ImportedKeyboardRoute {
  /// Keep both commands off the route compiler's worker stack, as for SheetHandoff.
  final class ApplicationMenu: Codable, Equatable, Sendable {
    public let open: Command.Application
    public let menu: Command.MenuBar

    init(open: Command.Application, menu: Command.MenuBar) {
      self.open = open
      self.menu = menu
    }

    public static func == (lhs: ApplicationMenu, rhs: ApplicationMenu) -> Bool {
      lhs.open == rhs.open && lhs.menu == rhs.menu
    }
  }
}

public extension ConfigurationDocument.Workflow {
  var originalApplicationMenu: ConfigurationFile.ImportedKeyboardRoute.ApplicationMenu? {
    guard execution == "serial" else { return nil }

    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard enabled.count == 2, enabled[0].id != enabled[1].id,
          enabled[0].kind == "applicationCommand", enabled[1].kind == "menuBarCommand" else { return nil }

    var step = self
    step.commands = [enabled[0]]
    guard let open = step.originalApplicationSequenceOpen,
          open.modifiers.isSubset(of: [.waitForAppToLaunch, .switchSpace]) else { return nil }

    step.commands = [enabled[1]]
    guard let menu = step.originalMenuBar else { return nil }

    return .init(open: open, menu: menu)
  }

  /// Qualify the action only. The imported shortcut compiler still owns the
  /// physical path, app precedence, unsupported claims, and activation review.
  var originalApplicationSequenceOpen: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, row.kind == "applicationCommand",
          let source = row.legacyPayload?.source, case let .application(command) = row.content,
          command.action == .open, command.supportsManualExecution,
          ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          command.meta.delay == nil, command.meta.notification == nil,
          command.meta.variableName == nil else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          let body = envelope["applicationCommand"] as? [String: Any],
          Set(body.keys).isSubset(of: ["action", "application", "meta", "modifiers"]),
          let metadata = body["meta"] as? [String: Any], Set(metadata.keys).isSubset(of: ["id", "name", "enabled"]),
          let archived = try? JSONDecoder()
            .decode([String: Command.Application].self, from: data)["applicationCommand"],
          archived.application == command.application, archived.meta == command.meta else { return nil }

    // Reviewed v4 Open + Switch Space is intentional even when the archive
    // was Peek. The same conversion must never discard another saved option.
    let unchanged = archived.action == .open && archived.modifiers == command.modifiers
    let switchesSpace = (archived.action == .open || archived.action == .peek) &&
      command.modifiers == archived.modifiers.union([.switchSpace])
    guard unchanged || switchesSpace, command.application.path.hasPrefix("/") else { return nil }

    let url = URL(fileURLWithPath: command.application.path)
    guard url.pathExtension == "app", let bundle = Bundle(url: url),
          bundle.bundleIdentifier == command.application.bundleIdentifier,
          let executable = bundle.executableURL,
          FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }

    return command
  }
}
