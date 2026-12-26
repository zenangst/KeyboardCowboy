import Commands

public extension ConfigurationDocument.CommandRow {
  var metadataName: String? { content.commandMetadata?.name }

  var hasConflictingIdentity: Bool {
    guard let metadata = content.commandMetadata else { return false }

    return metadata.id != id
  }

  var isEffectivelyEnabled: Bool {
    isEnabled != false && content.commandMetadata?.isEnabled != false
  }

  internal var requiresDisabledWorkflow: Bool {
    isDisabledCustomPoint || (requiresFileInterpreter && content.commandMetadata?.isEnabled != false)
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
    case let .script(command), let .selectionProducer(command, _), let .outputJXA(command, _, _): command.meta
    case let .mouse(command): command.meta
    case let .menuBar(command): command.meta
    case let .uiElement(command): command.meta
    case let .buttonPredicate(_, _, metadata): metadata
    case let .runWorkflow(command): command.meta
    case let .navigation(_, metadata), let .dock(_, metadata), let .showNotificationCenter(metadata),
         let .dismissNotification(metadata), let .openNotification(metadata), let .openNotificationDetails(metadata),
         let .activateLastApplication(metadata), let .legacyUserMode(_, _, metadata), let .userMode(_, _, metadata),
         let .unresolvedUserMode(_, _, _, _, metadata), let .unresolvedCommandLine(_, metadata),
         let .keyboardPanel(_, _, metadata),
         let .repeatLastWorkflow(metadata):
      metadata
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      nil
    }
  }

  func enablingMetadata() -> Self {
    guard var metadata = commandMetadata, metadata.isEnabled == false else { return self }

    metadata.isEnabled = true
    return replacingMetadata(metadata)
  }

  func replacingMetadata(_ metadata: Command.Metadata) -> Self {
    MetadataEdit(metadata: metadata).apply(to: self)
  }

  private struct MetadataEdit {
    typealias Content = ConfigurationDocument.CommandRow.Content
    let metadata: Command.Metadata
    func update<C: Command.MetaDataProviding>(_ command: C) -> C {
      var copy = command
      copy.meta = metadata
      return copy
    }

    func apply(to content: Content) -> Content {
      switch content {
      case let .windowFocus(command): .windowFocus(update(command))
      case let .windowTiling(command): .windowTiling(update(command))
      case let .windowManagement(command): .windowManagement(update(command))
      case let .windowTidy(command): .windowTidy(update(command))
      case let .windowSystem(command): .windowSystem(update(command))
      case let .inputSource(command): .inputSource(update(command))
      case let .keyboardSequence(command): .keyboardSequence(update(command))
      default: application(to: content)
      }
    }

    func application(to content: Content) -> Content {
      switch content {
      case let .open(command): .open(update(command))
      case let .application(command): .application(update(command))
      case let .appFocus(command): .appFocus(update(command))
      case let .text(command):
        switch command.kind {
        case let .insertText(insertion): .text(.init(kind: .insertText(update(insertion))))
        }
      case let .shortcut(command): .shortcut(update(command))
      case let .script(command): .script(update(command))
      case let .mouse(command): .mouse(update(command))
      default: interaction(to: content)
      }
    }

    func interaction(to content: Content) -> Content {
      switch content {
      case let .menuBar(command): .menuBar(update(command))
      case let .uiElement(command): .uiElement(update(command))
      case let .buttonPredicate(match, ids, _): .buttonPredicate(match, ids: ids, metadata: metadata)
      case .activateLastApplication: .activateLastApplication(metadata)
      case let .keyboardPanel(action, id, _): .keyboardPanel(action, macroID: id, metadata: metadata)
      case let .userMode(action, modeID, _): .userMode(action, modeID: modeID, metadata: metadata)
      case let .legacyUserMode(action, modeID, _): .legacyUserMode(
          action,
          modeID: modeID,
          metadata: metadata,
        )
      case .repeatLastWorkflow: .repeatLastWorkflow(metadata)
      case let .runWorkflow(command): .runWorkflow(update(command))
      default: system(to: content)
      }
    }

    func system(to content: Content) -> Content {
      switch content {
      case let .navigation(action, _): .navigation(action, metadata: metadata)
      case let .dock(action, _): .dock(action, metadata: metadata)
      case .showNotificationCenter: .showNotificationCenter(metadata)
      case .dismissNotification: .dismissNotification(metadata)
      case .openNotification: .openNotification(metadata)
      case .openNotificationDetails: .openNotificationDetails(metadata)
      default: content
      }
    }
  }
}
