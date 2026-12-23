import Commands
import Migration

extension ConfigurationDocument.CommandRow {
  var systemAction: String? {
    guard kind == "systemCommand", !id.isEmpty, !hasConflictingIdentity else { return nil }

    switch content {
    case let .dock(action, _): return action.rawValue
    case .showNotificationCenter: return "showNotificationCenter"
    case .activateLastApplication: return "activateLastApplication"
    case let .windowSystem(command): return command.kind.rawValue
    default: return nil
    }
  }

  var canMigrateSystemAction: Bool {
    guard let action = systemAction else { return false }

    return canRoundTripLegacyPayload("systemCommand", as: V3SystemCommand.self, accepting: {
      $0.meta.id == id && ($0.kind == action ||
        (Command.WindowSystem.Kind(rawValue: $0.kind) != nil && editableWindowSystem != nil))
    })
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableNavigation: NavigationAction? {
    guard !id.isEmpty, !hasConflictingIdentity, legacyPayload == nil,
          case let .navigation(action, _) = content else { return nil }

    return action
  }
}

public extension ConfigurationFile {
  enum SystemCommand: Sendable {
    case dock(ConfigurationDocument.CommandRow.DockAction)
    case showNotificationCenter
    case navigation(ConfigurationDocument.CommandRow.NavigationAction)

    public var name: String {
      switch self {
      case .dock(.applicationWindows): "Application Windows"
      case .dock(.missionControl): "Mission Control"
      case .dock(.showDesktop): "Show Desktop"
      case .showNotificationCenter: "Show Notification Center"
      case .navigation(.openAppInSpace): "Open App in Space"
      case .navigation(.desktop): "Switch to Desktop"
      case .navigation(.moveWindowToDesktop): "Move Window to Desktop"
      case .navigation(.nextSpace): "Next Space"
      case .navigation(.previousSpace): "Previous Space"
      case .navigation(.backSpace): "Back to Previous Space"
      case .navigation(.lastFocusedWindow): "Last Focused Window"
      }
    }
  }

  mutating func appendSystemCommand(
    _ command: SystemCommand, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try workflow(at: address)
    if case let .navigation(navigation) = command, !navigation.isValid {
      throw ConfigurationWriter.SaveError.invalidOpenApplication
    }

    let name = command.name
    let metadata = Command.Metadata(name: name)
    let content: ConfigurationDocument.CommandRow.Content = switch command {
    case let .dock(action): .dock(action, metadata: metadata)
    case .showNotificationCenter: .showNotificationCenter(metadata)
    case let .navigation(action): .navigation(action, metadata: metadata)
    }
    if workflow.commands.count == 1, let row = workflow.commands.first, row.isEffectivelyEnabled,
       case let .uiElement(button) = row.content, button.isValid {
      throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
    }

    try editWorkflow(at: address) {
      $0.commands.append(.init(
        id: metadata.id, name: name, isEnabled: true, kind: "systemCommand", content: content,
      ))
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  mutating func setNavigation(
    _ action: ConfigurationDocument.CommandRow.NavigationAction,
    at address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) throws {
    guard action.isValid else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let workflow = try workflow(at: address)
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    let row = workflow.commands[index]
    guard let previous = row.editableNavigation, let metadata = row.content.commandMetadata
    else { throw ConfigurationWriter.SaveError.unsupportedSource }
    guard previous != action else { return }

    switch (previous, action) {
    case (.desktop, .desktop), (.moveWindowToDesktop, .moveWindowToDesktop), (.openAppInSpace, .openAppInSpace),
         (.nextSpace, .nextSpace), (.previousSpace, .previousSpace), (.lastFocusedWindow, .lastFocusedWindow):
      break
    default: throw ConfigurationWriter.SaveError.unsupportedSource
    }

    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
        content: .navigation(action, metadata: metadata),
      )
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }
}
