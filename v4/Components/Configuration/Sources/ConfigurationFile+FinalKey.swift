import Commands
import Foundation

public extension ConfigurationFile {
  static func isMenuSelectionChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    guard (5 ... 7).contains(rows.count), Set(rows.map(\.id)).count == rows.count,
          rows.allSatisfy(\.isPlainChainStep) else { return false }

    var core = rows[...]
    if core.first?.editableAppleScriptPath != nil { core.removeFirst() }
    if core.last?.nativeShell != nil { core.removeLast() }
    guard core.count == 5, core.first?.isButtonChainMenu == true, core.last?.isSingleLayoutKey == true else {
      return false
    }

    let elements = core.dropFirst().dropLast().compactMap(\.editableUIElementButton)
    return elements.map(\.role) == [.button, .popUpButton, .wildcard] &&
      elements.map(\.property) == [.title, .identifier, .title] &&
      elements.allSatisfy { $0.predicateID?.isEmpty == false }
  }

  mutating func appendMenuSelection(
    at address: ConfigurationWriter.WorkflowAddress, button: String, popup: String, title: String,
    key: Command.KeyboardSequence.LayoutPlayback.Key,
  ) throws {
    guard [button, popup, title].allSatisfy(Command.UIElement.isValidMatchValue) else {
      throw ConfigurationWriter.SaveError.invalidUIElementMatch
    }

    let sequence = Command.KeyboardSequence(
      layoutPlayback: .init(keys: [key], iterations: 1), meta: .init(name: "Send Keystrokes"),
    )
    guard sequence.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

    try editWorkflow(at: address) { workflow in
      guard Self.canAppendMenuButtons(to: workflow.commands), workflow.hasManualUIContext
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

      workflow.execution = "serial"
      workflow.commands.append(.chainElement(button, role: .button, property: .title))
      workflow.commands.append(.chainElement(popup, role: .popUpButton, property: .identifier))
      workflow.commands.append(.chainElement(title, role: .wildcard, property: .title))
      workflow.commands.append(.init(
        id: sequence.id, name: sequence.name, isEnabled: true, kind: "keyboardSequence",
        content: .keyboardSequence(sequence),
      ))
    }
    requiresActivationReview = true
  }

  static func canAppendFinalKey(to rows: [ConfigurationDocument.CommandRow]) -> Bool {
    rows.allSatisfy(\.isEffectivelyEnabled) && rows.isFinalKeyPrefix
  }

  static func isFinalKeyChain(_ rows: [ConfigurationDocument.CommandRow]) -> Bool {
    guard (3 ... 4).contains(rows.count), Set(rows.map(\.id)).count == rows.count,
          rows.allSatisfy(\.isPlainChainStep), let last = rows.last, last.isSingleLayoutKey,
          let button = rows[rows.count - 2].editableUIElementButton,
          button.role == .button, button.property == .description, button.predicateID?.isEmpty == false
    else { return false }

    if rows[0].isButtonChainMenu {
      guard rows.count == 4, let text = rows[1].editableUIElementButton else { return false }

      return text.role == .staticText && text.property == .value && text.predicateID?.isEmpty == false
    }
    return Array(rows.dropLast(2)).isFinalKeyPrefix
  }

  mutating func appendFinalKey(
    at address: ConfigurationWriter.WorkflowAddress, text: String?, description: String,
    key: Command.KeyboardSequence.LayoutPlayback.Key,
  ) throws {
    guard Command.UIElement.isValidMatchValue(description), text.map(Command.UIElement.isValidMatchValue) ?? true
    else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }

    let sequence = Command.KeyboardSequence(
      layoutPlayback: .init(keys: [key], iterations: 1), meta: .init(name: "Send Keystrokes"),
    )
    guard sequence.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

    try editWorkflow(at: address) { workflow in
      guard Self.canAppendFinalKey(to: workflow.commands), workflow.hasManualUIContext,
            workflow.commands[0].isButtonChainMenu == (text != nil)
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

      if workflow.execution == nil { workflow.execution = "serial" }
      if let text { workflow.commands.append(.chainElement(text, role: .staticText, property: .value)) }
      workflow.commands.append(.chainElement(description, role: .button, property: .description))
      workflow.commands.append(.init(
        id: sequence.id, name: sequence.name, isEnabled: true, kind: "keyboardSequence",
        content: .keyboardSequence(sequence),
      ))
      guard workflow.allowsPinnedInput, Self.isFinalKeyChain(workflow.commands)
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }
    }
    requiresActivationReview = true
  }
}

private extension Array<ConfigurationDocument.CommandRow> {
  var isFinalKeyPrefix: Bool {
    guard (1 ... 2).contains(count), allSatisfy(\.isPlainChainStep) else { return false }

    if count == 1, self[0].isButtonChainMenu { return true }
    guard last?.editableMouseClick?.isSupportedSavedLeftClick == true else { return false }

    return count == 1 || (self[0].id != self[1].id && self[0].editableKeyboardSequence?.keys.count == 1)
  }
}

extension ConfigurationDocument.CommandRow {
  fileprivate var isPlainChainStep: Bool {
    guard legacyPayload == nil, !hasConflictingIdentity, let meta = content.commandMetadata else { return false }

    return meta.delay == nil && meta.notification == nil && meta.variableName == nil
  }

  static func chainElement(
    _ value: String, role: Command.UIElement.Role, property: Command.UIElement.Property,
  ) -> Self {
    let meta = Command.Metadata(name: role == .staticText ? "Static Text" : "UI Element Button")
    var element = Command.UIElement(role: role, property: property, value: value, meta: meta)
    element.predicateID = UUID().uuidString
    return .init(id: meta.id, name: meta.name, isEnabled: true, kind: "uiElementCommand", content: .uiElement(element))
  }
}
