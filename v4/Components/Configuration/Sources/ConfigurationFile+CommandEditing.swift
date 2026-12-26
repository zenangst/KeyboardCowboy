import ApplicationCatalog
import Commands
import Foundation
import KeyCodeSystem

public extension ConfigurationFile {
  mutating func duplicateCommand(_ commandID: String, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard !commandID.isEmpty, let index = Self.uniqueIndex(commandID, in: workflow.commands),
          !workflow.commands[index].hasConflictingIdentity else { throw ConfigurationWriter.SaveError.commandNotFound }

    if Self.canEditUIElements(in: workflow.commands) || workflow.commands[index].editableButtonPredicate != nil {
      throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
    }
    if case .uiElement = workflow.commands[index].content {
      throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
    }

    let copy = try workflow.commands[index].duplicate(from: workflow.id)
    try editWorkflow(at: address) { $0.commands.insert(copy, at: index + 1) }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  mutating func removeCommand(_ commandID: String, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    try editWorkflow(at: address) { $0.commands.remove(at: index) }
    if workflow.hasExplicitActivation || workflow.hasPinnedUIChain { requiresActivationReview = true }
  }

  mutating func setCommandEnabled(
    _ isEnabled: Bool, commandID: String, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try workflow(at: address)
    guard !commandID.isEmpty, let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    let row = workflow.commands[index]
    guard row.isEffectivelyEnabled != isEnabled else { return }

    if case .unresolvedUserMode = row.content { throw ConfigurationWriter.SaveError.unsupportedSource }
    if case .unresolvedCommandLine = row.content { throw ConfigurationWriter.SaveError.unsupportedSource }

    if isEnabled, row.isDisabledCustomPoint { throw ConfigurationWriter.SaveError.unsupportedSource }

    if isEnabled, case let .script(script) = row.content,
       script.shellExecution?.isTemplate == true || (row.requiresFileInterpreter && !script.meta.isEnabled) ||
       Self.isMenuSelectionChain(workflow.commands) {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    let content = isEnabled ? row.content.enablingMetadata() : row.content
    var digest = row.keyboardScriptDigest
    if schemaVersion == 1, row.pinnedShell != nil,
       workflow.importedKeyboardRoute != nil || workflow.hasSingleLegacyChord,
       case let .script(script) = content {
      digest = ConfigurationDocument.CommandRow.scriptDigest(script)
    }
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: isEnabled, kind: row.kind,
        content: content, legacyPayload: row.legacyPayload, inlineShellRevision: row.inlineShellRevision,
        keyboardScriptDigest: digest,
      )
      if isEnabled, row.legacyPayload == nil, row.inlineShellRevision == nil, row.editableLiteralInlineShell != nil {
        $0.commands[index].inlineShellRevision = UUID()
      }
    }
    if workflow.hasExplicitActivation || workflow.hasPinnedUIChain { requiresActivationReview = true }
  }

  func canReorderCommands(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    ((try? reorderableWorkflow(at: address).commands.count) ?? 0) > 1
  }

  mutating func moveCommand(
    _ commandID: String, direction: CommandMoveDirection, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try reorderableWorkflow(at: address)
    guard let index = workflow.commands.firstIndex(where: { $0.id == commandID }) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    let destination = index + (direction == .up ? -1 : 1)
    guard workflow.commands.indices.contains(destination) else { return }

    try editWorkflow(at: address) { $0.commands.swapAt(index, destination) }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  mutating func moveCommand(
    _ commandID: String, toOffset offset: Int, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try reorderableWorkflow(at: address)
    guard let index = workflow.commands.firstIndex(where: { $0.id == commandID }),
          (0 ... workflow.commands.count).contains(offset)
    else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    let destination = offset > index ? offset - 1 : offset
    guard index != destination else { return }

    try editWorkflow(at: address) {
      let command = $0.commands.remove(at: index)
      $0.commands.insert(command, at: destination)
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  private func reorderableWorkflow(
    at address: ConfigurationWriter.WorkflowAddress,
  ) throws -> ConfigurationDocument.Workflow {
    let workflow = try workflow(at: address)
    guard !workflow.hasPinnedUIChain else {
      throw ConfigurationWriter.SaveError.unsupportedUIElementButton
    }

    let ids = Set(workflow.commands.map(\.id))
    guard ids.count == workflow.commands.count, !ids.contains("") else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    return workflow
  }

  mutating func setWindowFocus(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.WindowFocus.Kind,
  ) throws {
    guard kind.isSupportedManually else { throw ConfigurationWriter.SaveError.unsupportedWindowFocus }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
              var command = workflow.commands[index].editableWindowFocus
        else { throw ConfigurationWriter.SaveError.unsupportedWindowFocus }
        guard command.kind != kind else { return }

        let row = workflow.commands[index]
        command.kind = kind
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .windowFocus(command), legacyPayload: row.legacyPayload,
        )
      } else {
        let name = switch kind {
        case .moveFocusToNextWindowGlobal: "Next Window"
        case .moveFocusToPreviousWindowGlobal: "Previous Window"
        default: String(localized: kind.focusLabel)
        }
        workflow.commands.append(.windowFocus(kind, name: name))
      }
      needsReview = workflow.hasExplicitActivation
      if commandID != nil, workflow.commands.count == 1 { workflow.importedKeyboardRoute = nil }
    }
    if needsReview { requiresActivationReview = true }
  }

  mutating func setCommandText(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, input: String,
    mode: Command.Text.Insertion.Mode? = nil, actions: Set<Command.Text.Insertion.Action>? = nil,
  ) throws {
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
          throw ConfigurationWriter.SaveError.unsupportedTextCommand
        }

        let row = workflow.commands[index]
        guard let previous = row.editableTextInsertion
        else { throw ConfigurationWriter.SaveError.unsupportedTextCommand }

        let insertion = Command.Text.Insertion(
          input: input, mode: mode ?? previous.mode, actions: actions ?? previous.actions, meta: previous.meta,
        )
        guard insertion != previous || !input.utf8.elementsEqual(previous.input.utf8) else { return }
        guard !input.isEmpty, insertion.isValid else { throw ConfigurationWriter.SaveError.invalidCommandText }

        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .text(.init(kind: .insertText(insertion))), legacyPayload: row.legacyPayload,
        )
      } else {
        let name = "Insert Text"
        let insertion = Command.Text.Insertion(
          input: input,
          mode: mode ?? .instant,
          actions: actions ?? [],
          meta: .init(name: name),
        )
        guard !input.isEmpty, insertion.isValid else { throw ConfigurationWriter.SaveError.invalidCommandText }

        workflow.commands.append(.init(
          id: insertion.meta.id, name: name, isEnabled: true, kind: "textCommand",
          content: .text(.init(kind: .insertText(insertion))),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }

  func editableOpenCommand(at address: ConfigurationWriter.WorkflowAddress, commandID: String) -> Command.Open? {
    guard let workflow = try? workflow(at: address), let index = Self.uniqueIndex(commandID, in: workflow.commands)
    else { return nil }

    return workflow.commands[index].editableOpenCommand
  }

  private func openVariables(in workflow: ConfigurationDocument.Workflow, before index: Int?) -> Set<String> {
    var prefix = workflow
    if let index { prefix.commands = Array(workflow.commands.prefix(index)) }
    var variables: Set<String> = []
    guard case .steps = executionSupport(for: prefix, variables: &variables) else { return [] }

    return variables
  }

  mutating func setOpenCommand(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, path: String,
    application: ApplicationCatalog.Application?, reuseBrowserTab: Bool? = nil,
  ) throws {
    let workflow = try workflow(at: address)
    let index = commandID.flatMap { Self.uniqueIndex($0, in: workflow.commands) }
    let row = index.map { workflow.commands[$0] }
    let previous = row?.editableOpenCommand
    let reuse = Command.Open.canEditSafariTabReuse(path: path, application: application)
      ? reuseBrowserTab ?? previous?.reuseBrowserTab : previous?.reuseBrowserTab
    if commandID != nil {
      guard let previous else { throw ConfigurationWriter.SaveError.unsupportedOpenCommand }
      guard !previous.path.utf8.elementsEqual(path.utf8) || previous.application != application
        || previous.reuseBrowserTab != reuse else { return }
    }

    let command = Command.Open(
      application: application, path: path, reuseBrowserTab: reuse,
      meta: previous?.meta ?? .init(name: "Open"),
    )
    guard command.supportsSavedDestination(variables: openVariables(in: workflow, before: index)) else {
      throw ConfigurationWriter.SaveError.invalidOpenDestination
    }

    if let application, !Command.Open.isBundleIdentifier(application.bundleIdentifier) {
      throw ConfigurationWriter.SaveError.invalidOpenApplication
    }

    try editWorkflow(at: address) { workflow in
      if let index, let row {
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .open(command), legacyPayload: row.legacyPayload,
        )
      } else {
        workflow.commands.append(.init(
          id: command.meta.id, name: command.meta.name, isEnabled: true, kind: "openCommand", content: .open(command),
        ))
      }
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  mutating func setSentKeystrokes(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, keys: [Command.KeyboardSequence.Key],
  ) throws {
    try setPlayback(at: address, commandID: commandID, command: .init(keys: keys, meta: .init(name: "Send Keystrokes")))
  }

  mutating func setLayoutPlayback(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?,
    playback: Command.KeyboardSequence.LayoutPlayback,
  ) throws {
    try setPlayback(
      at: address, commandID: commandID, command: .init(layoutPlayback: playback, meta: .init(name: "Send Keystrokes")),
    )
  }

  private mutating func setPlayback(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, command: Command.KeyboardSequence,
  ) throws {
    let workflow = try workflow(at: address)
    guard command.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }
    guard let commandID else {
      guard !workflow.hasPinnedUIChain else { throw ConfigurationWriter.SaveError.unsupportedSentKeystrokes }

      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.meta.id, name: command.meta.name, isEnabled: true, kind: "keyboardSequence",
          content: .keyboardSequence(command),
        ))
      }
      if workflow.hasExplicitActivation { requiresActivationReview = true }
      return
    }
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let previous = workflow.commands[index].editableKeyboardSequence
    else { throw ConfigurationWriter.SaveError.unsupportedSentKeystrokes }

    var command = command
    command.meta = previous.meta
    guard command != previous else { return }

    let row = workflow.commands[index]
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
        content: .keyboardSequence(command), legacyPayload: row.legacyPayload,
      )
      if let route = $0.importedKeyboardRoute,
         route.replacementNotification != nil || route.generatedKeyboardSequence?.meta.notification != nil,
         command.reviewedPlayback != previous.reviewedPlayback {
        $0.importedKeyboardRoute = nil
      }
      guard !workflow.hasPinnedUIChain || $0.hasPinnedUIChain
      else { throw ConfigurationWriter.SaveError.unsupportedSentKeystrokes }
    }
    if workflow.hasExplicitActivation || workflow.hasPinnedUIChain { requiresActivationReview = true }
  }

  mutating func setInputSource(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, inputSourceID: String,
  ) throws {
    let name = "Change Input Source"
    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard !commandID.isEmpty, let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
          throw ConfigurationWriter.SaveError.commandNotFound
        }

        let row = workflow.commands[index]
        guard case let .inputSource(previous) = row.content else {
          throw ConfigurationWriter.SaveError.unsupportedInputSourceCommand
        }

        let command = Command.InputSource(
          inputSourceID: inputSourceID, meta: previous.meta,
          sourceCommandID: previous.sourceCommandID, sourceName: previous.sourceName,
        )
        guard command.isValid else { throw ConfigurationWriter.SaveError.invalidInputSource }
        guard previous.inputSourceID != inputSourceID else { return }

        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .inputSource(command), legacyPayload: row.legacyPayload,
        )
      } else {
        let command = Command.InputSource(inputSourceID: inputSourceID, meta: .init(name: name))
        guard command.isValid else { throw ConfigurationWriter.SaveError.invalidInputSource }

        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "inputSourceCommand", content: .inputSource(command),
        ))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }
}
