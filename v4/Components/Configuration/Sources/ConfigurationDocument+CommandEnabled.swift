import Commands

public extension ConfigurationDocument.CommandRow {
  var isEffectivelyEnabled: Bool {
    isEnabled != false && content.isMetadataEnabled
  }
}

extension ConfigurationDocument.CommandRow.Content {
  fileprivate var isMetadataEnabled: Bool {
    switch self {
    case let .windowFocus(command): command.meta.isEnabled
    case let .windowTiling(command): command.meta.isEnabled
    case let .windowManagement(command): command.meta.isEnabled
    case let .windowTidy(command): command.meta.isEnabled
    case let .windowSystem(command): command.meta.isEnabled
    case let .inputSource(command): command.meta.isEnabled
    case let .keyboardSequence(command): command.meta.isEnabled
    case let .open(command): command.meta.isEnabled
    case let .application(command): command.meta.isEnabled
    case let .appFocus(command): command.meta.isEnabled
    case let .text(command):
      switch command.kind {
      case let .insertText(insertion): insertion.meta.isEnabled
      }
    case let .shortcut(command): command.meta.isEnabled
    case let .script(command): command.meta.isEnabled
    case let .mouse(command): command.meta.isEnabled
    case let .menuBar(command): command.meta.isEnabled
    case let .uiElement(command): command.meta.isEnabled
    case let .runWorkflow(command): command.meta.isEnabled
    case let .navigation(_, metadata), let .dock(_, metadata), let .showNotificationCenter(metadata), let .dismissNotification(metadata),
         let .activateLastApplication(metadata), let .legacyUserMode(_, _, metadata), let .repeatLastWorkflow(metadata):
      metadata.isEnabled
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      true
    }
  }

  func enablingMetadata() -> Self {
    guard !isMetadataEnabled else { return self }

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
    case let .legacyUserMode(action, modeID, metadata): .legacyUserMode(action, modeID: modeID, metadata: enable(metadata))
    case let .repeatLastWorkflow(metadata): .repeatLastWorkflow(enable(metadata))
    case let .runWorkflow(command): .runWorkflow(enable(command))
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      self
    }
  }
}
