import ApplicationCatalog
import Commands

public extension ConfigurationFile {
  mutating func setMenuBar(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, names: [String],
    application: ApplicationCatalog.Application?,
  ) throws {
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      let name = "Menu Bar"
      let tokens = names.map(Command.MenuBar.Token.menuItem)
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              let previous = workflow.commands[index].editableMenuBarPath
        else { throw ConfigurationWriter.SaveError.unsupportedMenuBarCommand }

        let sameTarget = previous.command.application == application
        if sameTarget, previous.names.elementsEqual(names, by: { $0.utf8.elementsEqual($1.utf8) }) { return }

        let target = sameTarget ? previous.command.application : application
        let command = Command.MenuBar(application: target, tokens: tokens, meta: previous.command.meta)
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
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}
