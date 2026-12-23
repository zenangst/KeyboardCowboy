import Commands

public extension ConfigurationFile {
  mutating func setMouseClick(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.Mouse.Kind,
  ) throws {
    let command = Command.Mouse(kind: kind, meta: .init(name: "Mouse Click"))
    guard command.isRelativeClick else { throw ConfigurationWriter.SaveError.unsupportedMouseClick }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      let chain = workflow.hasPinnedUIChain
      guard !chain || (commandID != nil && command.isSupportedSavedLeftClick)
      else { throw ConfigurationWriter.SaveError.unsupportedMouseClick }

      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              var existing = workflow.commands[index].editableMouseClick
        else { throw ConfigurationWriter.SaveError.unsupportedMouseClick }
        guard existing.kind != kind else { return }

        let row = workflow.commands[index]
        existing.kind = kind
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .mouse(existing), legacyPayload: row.legacyPayload,
        )
      } else {
        workflow.commands.append(.init(
          id: command.meta.id, name: command.meta.name, isEnabled: command.meta.isEnabled,
          kind: "mouseCommand", content: .mouse(command),
        ))
      }
      needsReview = chain || workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }

  static func canAppendMouseText(to rows: [ConfigurationDocument.CommandRow]) -> Bool {
    rows.count == 1 && rows[0].isEffectivelyEnabled && (rows[0].isTextChainClick || rows[0].isTextChainPopup)
  }

  static func isPinnedTextChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    guard (2 ... 3).contains(rows.count), rows[0].isTextChainClick || (rows.count == 2 && rows[0].isTextChainPopup),
          Set(rows.map(\.id)).count == rows.count else { return false }

    // Predicate IDs are local to the command. Two rows can retain the same nested ID.
    return rows.dropFirst().allSatisfy { row in
      guard let text = row.editableUIElementButton else { return false }

      return text.role == .staticText && text.property == .value && text.predicateID?.isEmpty == false &&
        text.meta.delay == nil && text.meta.notification == nil && text.meta.variableName == nil
    }
  }

  mutating func appendMouseText(at address: ConfigurationWriter.WorkflowAddress, values: [String]) throws {
    guard (1 ... 2).contains(values.count), values.allSatisfy(Command.UIElement.isValidMatchValue)
    else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }

    try editWorkflow(at: address) { workflow in
      if workflow.execution == nil { workflow.execution = "serial" }
      guard Self.canAppendMouseText(to: workflow.commands), workflow.allowsPinnedInput,
            values.count == 1 || workflow.commands[0].isTextChainClick
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

      for value in values {
        workflow.commands.append(.chainElement(value, role: .staticText, property: .value))
      }
    }
    requiresActivationReview = true
  }
}

extension ConfigurationDocument.Workflow {
  var allowsPinnedInput: Bool {
    (execution == "serial" || execution == "concurrent") && hasManualUIContext
  }
}

extension ConfigurationDocument.CommandRow {
  var isDisabledCustomPoint: Bool {
    guard kind == "mouseCommand", !id.isEmpty, legacyPayload == nil, isEnabled == false,
          case let .mouse(command) = content, case .click(.focused(.custom)) = command.kind else { return false }

    return command.meta.id == id && !command.meta.isEnabled && command.meta.variableName == nil
  }
}

public extension ConfigurationDocument.CommandRow {
  fileprivate var isTextChainPopup: Bool {
    guard let popup = editableUIElementButton else { return false }

    return popup.role == .popUpButton && popup.property == .identifier && popup.predicateID?.isEmpty == false &&
      popup.meta.delay == nil && popup.meta.notification == nil && popup.meta.variableName == nil
  }

  fileprivate var isTextChainClick: Bool {
    guard legacyPayload == nil, let click = editableMouseClick, click.isSupportedSavedLeftClick else { return false }

    return (0 ... 500).contains(click.meta.delay ?? 0) &&
      click.meta.notification == nil && click.meta.variableName == nil
  }

  var editableMouseClick: Command.Mouse? {
    guard !id.isEmpty, !hasConflictingIdentity, kind == nil || kind == "mouseCommand",
          case let .mouse(command) = content, command.isRelativeClick,
          canRoundTripLegacyPayload("mouseCommand", as: Command.Mouse.self, accepting: {
            $0.meta.id == id && $0.isRelativeClick
          })
    else { return nil }

    return command
  }
}
