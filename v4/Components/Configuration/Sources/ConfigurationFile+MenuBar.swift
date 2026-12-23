import ApplicationCatalog
import Commands

public extension ConfigurationFile {
  mutating func setMenuBar(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, tokens: [Command.MenuBar.Token],
    application: ApplicationCatalog.Application?,
  ) throws {
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      let name = "Menu Bar"
      let chain = workflow.hasPinnedUIChain
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableMenuBarCommand
        else { throw ConfigurationWriter.SaveError.unsupportedMenuBarCommand }

        let sameTarget = previous.application == application
        if sameTarget, previous.tokens.elementsEqual(tokens, by: { $0.hasSameTitles(as: $1) }) { return }

        let target = sameTarget ? previous.application : application
        let command = Command.MenuBar(application: target, tokens: tokens, meta: previous.meta)
        guard command.isSupportedSavedMenuPath else { throw ConfigurationWriter.SaveError.invalidMenuBarPath }

        let row = workflow.commands[index]
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .menuBar(command), legacyPayload: row.legacyPayload,
        )
      } else {
        let command = Command.MenuBar(application: application, tokens: tokens, meta: .init(name: name))
        guard command.isSupportedSavedMenuPath else { throw ConfigurationWriter.SaveError.invalidMenuBarPath }

        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "menuBarCommand", content: .menuBar(command),
        ))
      }
      guard !chain || workflow.hasPinnedUIChain else {
        throw ConfigurationWriter.SaveError.invalidMenuBarPath
      }

      needsReview = chain || workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableMenuBarCommand: Command.MenuBar? {
    menuBarCommand(requiringOriginal: false)
  }

  internal func menuBarCommand(requiringOriginal: Bool) -> Command.MenuBar? {
    guard !id.isEmpty, kind == nil || kind == "menuBarCommand",
          case let .menuBar(command) = content, command.isSupportedSavedMenuPath,
          canRoundTripLegacyPayload("menuBarCommand", as: Command.MenuBar.self, accepting: {
            $0.meta.id == id && $0.isSupportedSavedMenuPath && (!requiringOriginal || $0 == command)
          })
    else { return nil }

    return command
  }
}

private extension Command.MenuBar.Token {
  /// Swift String equality treats canonically equivalent titles as equal.
  func hasSameTitles(as other: Self) -> Bool {
    switch (self, other) {
    case let (.menuItem(name), .menuItem(otherName)):
      name.utf8.elementsEqual(otherName.utf8)
    case let (.menuItems(name, fallback), .menuItems(otherName, otherFallback)):
      name.utf8.elementsEqual(otherName.utf8) && fallback.utf8.elementsEqual(otherFallback.utf8)
    default:
      false
    }
  }
}
