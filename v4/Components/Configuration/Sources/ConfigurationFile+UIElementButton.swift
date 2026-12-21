import Commands

public extension ConfigurationFile {
  mutating func setUIElementButton(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, property: Command.UIElement.Property,
    value: String,
  ) throws {
    guard property != .value, Command.UIElement.isValidMatchValue(value) else {
      throw ConfigurationWriter.SaveError.invalidUIElementMatch
    }

    let workflow = try workflow(at: address)
    if let commandID {
      guard workflow.commands.count == 1, let row = workflow.commands.first, row.id == commandID,
            let previous = row.editableUIElementButton
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }
      guard previous.property != property || previous.value != value else { return }

      let command = Command.UIElement(property: property, value: value, meta: previous.meta)
      try editWorkflow(at: address) {
        $0.commands[0] = .init(
          id: row.id,
          name: row.name,
          isEnabled: row.isEnabled,
          kind: row.kind,
          content: .uiElement(command),
        )
      }
    } else {
      guard workflow.commands.isEmpty else { throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow }

      let name = "UI Element Button"
      let command = Command.UIElement(property: property, value: value, meta: .init(name: name))
      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "uiElementCommand", content: .uiElement(command),
        ))
      }
    }
    requiresActivationReview = true
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableUIElementButton: Command.UIElement? {
    guard !id.isEmpty, kind == nil || kind == "uiElementCommand", legacyPayload == nil,
          case let .uiElement(command) = content, command.role == .button, command.isValid
    else { return nil }

    return command
  }
}
