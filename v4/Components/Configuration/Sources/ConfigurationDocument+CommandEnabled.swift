import Commands

public extension ConfigurationDocument.CommandRow {
  var hasConflictingIdentity: Bool {
    guard let metadata = content.commandMetadata else { return false }

    return metadata.id != id
  }

  var isEffectivelyEnabled: Bool {
    isEnabled != false && content.commandMetadata?.isEnabled != false
  }
}

extension ConfigurationDocument.CommandRow.Content {
  var commandMetadata: Command.Metadata? {
    switch self {
    case let .windowFocus(command): command.meta
    case let .windowTiling(command): command.meta
    case let .windowManagement(command): command.meta
    case let .windowTidy(command): command.meta
    case let .windowSystem(command): command.meta
    case let .inputSource(command): command.meta
    case let .keyboardSequence(command): command.meta
    case let .open(command): command.meta
    case let .application(command): command.meta
    case let .appFocus(command): command.meta
    case let .text(command):
      switch command.kind {
      case let .insertText(insertion): insertion.meta
      }
    case let .shortcut(command): command.meta
    case let .script(command): command.meta
    case let .mouse(command): command.meta
    case let .menuBar(command): command.meta
    case let .uiElement(command): command.meta
    case let .runWorkflow(command): command.meta
    case let .navigation(_, metadata), let .dock(_, metadata), let .showNotificationCenter(metadata),
         let .dismissNotification(metadata), let .openNotification(metadata), let .openNotificationDetails(metadata),
         let .activateLastApplication(metadata), let .legacyUserMode(_, _, metadata), let .repeatLastWorkflow(metadata):
      metadata
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      nil
    }
  }

  func enablingMetadata() -> Self {
    guard commandMetadata?.isEnabled == false else { return self }

    func enable(_ metadata: Command.Metadata) -> Command.Metadata {
      var metadata = metadata
      metadata.isEnabled = true
      return metadata
    }

    func enable<C: Command.MetaDataProviding>(_ command: C) -> C {
      var command = command
      command.meta = enable(command.meta)
      return command
    }

    return switch self {
    case let .windowFocus(command): .windowFocus(enable(command))
    case let .windowTiling(command): .windowTiling(enable(command))
    case let .windowManagement(command): .windowManagement(enable(command))
    case let .windowTidy(command): .windowTidy(enable(command))
    case let .windowSystem(command): .windowSystem(enable(command))
    case let .navigation(action, metadata): .navigation(action, metadata: enable(metadata))
    case let .dock(action, metadata): .dock(action, metadata: enable(metadata))
    case let .showNotificationCenter(metadata): .showNotificationCenter(enable(metadata))
    case let .dismissNotification(metadata): .dismissNotification(enable(metadata))
    case let .openNotification(metadata): .openNotification(enable(metadata))
    case let .openNotificationDetails(metadata): .openNotificationDetails(enable(metadata))
    case let .inputSource(command): .inputSource(enable(command))
    case let .keyboardSequence(command): .keyboardSequence(enable(command))
    case let .open(command): .open(enable(command))
    case let .application(command): .application(enable(command))
    case let .appFocus(command): .appFocus(enable(command))
    case let .text(command):
      switch command.kind {
      case let .insertText(insertion): .text(.init(kind: .insertText(enable(insertion))))
      }
    case let .shortcut(command): .shortcut(enable(command))
    case let .script(command): .script(enable(command))
    case let .mouse(command): .mouse(enable(command))
    case let .menuBar(command): .menuBar(enable(command))
    case let .uiElement(command): .uiElement(enable(command))
    case let .activateLastApplication(metadata): .activateLastApplication(enable(metadata))
    case let .legacyUserMode(action, modeID, metadata): .legacyUserMode(
        action,
        modeID: modeID,
        metadata: enable(metadata)
      )
    case let .repeatLastWorkflow(metadata): .repeatLastWorkflow(enable(metadata))
    case let .runWorkflow(command): .runWorkflow(enable(command))
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      self
    }
  }
}
