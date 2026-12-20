import ApplicationCatalog
import Commands
import Foundation
import KeyCodeSystem

/// The v4-owned, editable on-disk model.
public struct ConfigurationFile: Codable, Sendable {
  public static let currentVersion = 1

  public enum CommandMoveDirection: Sendable {
    case up
    case down
  }

  public let schemaVersion: Int
  public var configurations: [ConfigurationDocument.Configuration]
  public var requiresActivationReview: Bool
  /// The old remap file stays intact; its activator now belongs to workflow groups.
  public private(set) var migratedLayerSource: UInt16?

  public mutating func importHeldKeyBindings(
    source: UInt16,
    bindings: [(input: UInt16, output: UInt16)],
    enabled: Bool,
    in configurationID: String,
    groupID: String,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) throws {
    guard migratedLayerSource == nil, !bindings.isEmpty,
          let configuration = Self.uniqueIndex(configurationID, in: configurations),
          let group = Self.uniqueIndex(groupID, in: configurations[configuration].groups)
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

    var edited = self
    var remaining = bindings
    var disabled: [ConfigurationWriter.WorkflowAddress] = []
    // Reconstruct the original family even when a newer importer has installed its held triggers.
    var original = self
    for g in original.configurations[configuration].groups.indices {
      for w in original.configurations[configuration].groups[g].workflows.indices {
        let workflow = original.configurations[configuration].groups[g].workflows[w]
        if workflow.keyboardSequenceActivation?.heldLeader == true, workflow.legacyLeaderDelay != nil {
          original.configurations[configuration].groups[g].workflows[w].keyboardSequenceActivation = nil
        }
      }
    }
    let archived = original.legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: true)
    for group in configurations[configuration].groups {
      for workflow in group.workflows {
        let route = archived[workflow.id]
        if let marker = workflow.reviewedQuoteLayerTap, marker.keys.first?.code == source, marker != route {
          throw ConfigurationWriter.SaveError.keyboardShortcutConflict
        }
        guard let route, route.keys.first?.code == source, let delay = workflow.legacyLeaderDelay else { continue }

        let sequence = Self.heldSequence(route, delay: delay)
        if let existing = workflow.keyboardSequenceActivation {
          guard existing.heldLeader == true, existing.minimumHoldMilliseconds == delay, existing.allowRepeat != true,
                existing.bundleIdentifier == nil, existing.chords.allSatisfy(\.modifiers.isEmpty),
                existing.chords.map(\.keyCode) == sequence.chords.map(\.keyCode)
          else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }
        }
        let address = ConfigurationWriter.WorkflowAddress(
          configurationID: configurationID,
          groupID: group.id,
          workflowID: workflow.id
        )
        if let index = remaining.firstIndex(where: { $0.input == sequence.chords[1].keyCode }) {
          let binding = remaining.remove(at: index)
          guard workflow.commands.count == 1, let row = workflow.commands.first,
                case let .keyboardSequence(previous) = row.content,
                row.isEffectivelyEnabled, row.legacyPayload != nil
          else {
            throw ConfigurationWriter.SaveError.keyboardShortcutConflict
          }

          let command = Command.KeyboardSequence(keys: [.init(keyCode: binding.output)], meta: previous.meta)
          guard command.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

          try edited.editWorkflow(at: address) {
            $0.commands[0] = .init(
              id: row.id,
              name: row.name,
              isEnabled: row.isEnabled,
              kind: "keyboardSequence",
              content: .keyboardSequence(command),
              legacyPayload: row.legacyPayload
            )
          }
          try edited.setKeyboardSequence(
            at: address,
            sequence: .init(chords: sequence.chords, heldLeader: true, allowRepeat: true)
          )
          if !enabled { disabled.append(address) }
        } else {
          try edited.setKeyboardSequence(at: address, sequence: sequence)
        }
      }
    }
    for binding in remaining {
      let id = UUID().uuidString
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: configurationID,
        groupID: groupID,
        workflowID: id
      )
      edited.configurations[configuration].groups[group].workflows.append(.init(
        id: id, name: "Key \(source) + \(binding.input) → \(binding.output)", isEnabled: true, commands: [],
      ))
      try edited.setSentKeystrokes(at: address, commandID: nil, keys: [.init(keyCode: binding.output)])
      try edited.setKeyboardSequence(at: address, sequence: .init(chords: [
        .init(keyCode: source, modifiers: []), .init(keyCode: binding.input, modifiers: []),
      ], heldLeader: true, allowRepeat: true))
      if !enabled { disabled.append(address) }
    }
    for address in disabled { try edited.setWorkflowEnabled(false, at: address) }
    edited.migratedLayerSource = source
    edited.requiresActivationReview = true
    self = edited
  }

  public init(configurations: [ConfigurationDocument.Configuration], requiresActivationReview: Bool = true) {
    schemaVersion = Self.currentVersion
    self.configurations = configurations
    self.requiresActivationReview = requiresActivationReview
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }

  public mutating func editWorkflow(
    at address: ConfigurationWriter.WorkflowAddress,
    _ edit: (inout ConfigurationDocument.Workflow) throws -> Void,
  ) throws {
    let (configuration, group, workflow) = try workflowIndices(at: address)
    var candidate = configurations[configuration].groups[group].workflows[workflow]
    let originalName = candidate.name
    try edit(&candidate)
    let updatedName = candidate.name
    if updatedName != originalName, updatedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw ConfigurationWriter.SaveError.invalidName
    }
    let original = configurations[configuration].groups[group].workflows[workflow]
    let conflicts = original.commands.filter(\.hasConflictingIdentity)
    let updatedConflicts = candidate.commands.filter(\.hasConflictingIdentity)
    if !conflicts.isEmpty || !updatedConflicts.isEmpty {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      guard try encoder.encode(conflicts) == encoder.encode(updatedConflicts) else {
        throw ConfigurationWriter.SaveError.commandNotFound
      }
    }
    configurations[configuration].groups[group].workflows[workflow] = candidate
  }

  public func workflow(at address: ConfigurationWriter.WorkflowAddress) throws -> ConfigurationDocument.Workflow {
    let (configuration, group, workflow) = try workflowIndices(at: address)
    return configurations[configuration].groups[group].workflows[workflow]
  }

  private func workflowIndices(at address: ConfigurationWriter.WorkflowAddress) throws -> (Int, Int, Int) {
    guard let configuration = Self.uniqueIndex(address.configurationID, in: configurations),
          let group = Self.uniqueIndex(address.groupID, in: configurations[configuration].groups),
          let workflow = Self.uniqueIndex(address.workflowID, in: configurations[configuration].groups[group].workflows)
    else { throw ConfigurationWriter.SaveError.workflowNotFound }

    return (configuration, group, workflow)
  }

  public mutating func duplicateWorkflow(at address: ConfigurationWriter.WorkflowAddress, withID id: String) throws {
    let (configuration, group, index) = try workflowIndices(at: address)
    let source = configurations[configuration].groups[group].workflows[index]
    let counts = workflowIDCounts
    guard !source.id.isEmpty, counts[source.id] == 1 else { throw ConfigurationWriter.SaveError.workflowNotFound }
    guard !id.isEmpty, counts[id] == nil, source.metadata == nil, source.legacyFields == nil,
          !source.commands.contains(where: \.hasConflictingIdentity)
    else {
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }

    let commands = try source.commands.map { try $0.duplicate(from: source.id) }
    let copy = ConfigurationDocument.Workflow(
      id: id, name: "\(source.name) Copy", isEnabled: source.isEnabled, commands: commands, execution: source.execution,
    )
    configurations[configuration].groups[group].workflows.append(copy)
  }

  public mutating func setWorkflowEnabled(_ isEnabled: Bool, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard workflow.isEnabled != isEnabled else { return }

    try editWorkflow(at: address) { $0.isEnabled = isEnabled }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public func workflowCallers(of workflowID: String) -> [String] {
    var callers: [String] = []
    for configuration in configurations {
      for group in configuration.groups {
        for workflow in group.workflows where workflow.commands.contains(where: { row in
          guard case let .runWorkflow(call) = row.content else { return false }

          return call.workflowID == workflowID
        }) {
          callers.append("\(configuration.name) › \(group.name) › \(workflow.name) (\(workflow.id))")
        }
      }
    }
    return callers
  }

  public mutating func removeWorkflow(at address: ConfigurationWriter.WorkflowAddress) throws {
    let (configuration, group, workflow) = try workflowIndices(at: address)
    let callers = workflowCallers(of: address.workflowID)
    guard callers.isEmpty else { throw ConfigurationWriter.SaveError.workflowReferenced(callers) }

    let removed = configurations[configuration].groups[group].workflows.remove(at: workflow)
    // Removing a route or a duplicate ID can expose another workflow.
    if removed.hasExplicitActivation || configurations.flatMap(\.groups).flatMap(\.workflows).contains(where: {
      $0.id == removed.id
    }) {
      requiresActivationReview = true
    }
  }

  public mutating func removeCommand(_ commandID: String, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    try editWorkflow(at: address) { $0.commands.remove(at: index) }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public mutating func setCommandEnabled(
    _ isEnabled: Bool, commandID: String, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try workflow(at: address)
    guard !commandID.isEmpty, let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    let row = workflow.commands[index]
    guard row.isEffectivelyEnabled != isEnabled else { return }

    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: isEnabled, kind: row.kind,
        content: isEnabled ? row.content.enablingMetadata() : row.content, legacyPayload: row.legacyPayload,
        inlineShellRevision: row.inlineShellRevision,
      )
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public func canReorderCommands(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    ((try? reorderableWorkflow(at: address).commands.count) ?? 0) > 1
  }

  public mutating func moveCommand(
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

  private func reorderableWorkflow(at address: ConfigurationWriter.WorkflowAddress) throws -> ConfigurationDocument
    .Workflow {
    let workflow = try workflow(at: address)
    let ids = Set(workflow.commands.map(\.id))
    guard ids.count == workflow.commands.count, !ids.contains("") else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    return workflow
  }

  public mutating func setWindowFocus(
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
    }
    if needsReview { requiresActivationReview = true }
  }

  public mutating func setCommandText(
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
        guard row.kind == nil || row.kind == "textCommand",
              case let .text(command) = row.content,
              case let .insertText(previous) = command.kind
        else { throw ConfigurationWriter.SaveError.unsupportedTextCommand }

        let insertion = Command.Text.Insertion(
          input: input, mode: mode ?? previous.mode, actions: actions ?? previous.actions, meta: previous.meta,
        )
        guard insertion != previous else { return }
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
          meta: .init(name: name)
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

  public func editableOpenCommand(at address: ConfigurationWriter.WorkflowAddress, commandID: String) -> Command.Open? {
    guard let workflow = try? workflow(at: address), let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let command = workflow.commands[index].roundTrippableOpenCommand,
          command.supportsSavedDestination(variables: openVariables(in: workflow, before: index))
    else { return nil }

    return command
  }

  private func openVariables(in workflow: ConfigurationDocument.Workflow, before index: Int?) -> Set<String> {
    var prefix = workflow
    if let index { prefix.commands = Array(workflow.commands.prefix(index)) }
    var variables: Set<String> = []
    guard case .steps = executionSupport(for: prefix, variables: &variables) else { return [] }

    return variables
  }

  public mutating func setOpenCommand(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, path: String,
    application: ApplicationCatalog.Application?, reuseBrowserTab: Bool? = nil,
  ) throws {
    let workflow = try workflow(at: address)
    let index = commandID.flatMap { Self.uniqueIndex($0, in: workflow.commands) }
    let row = index.map { workflow.commands[$0] }
    let previous = row?.roundTrippableOpenCommand
    let reuse = Command.Open.canEditSafariTabReuse(path: path, application: application)
      ? reuseBrowserTab ?? previous?.reuseBrowserTab : previous?.reuseBrowserTab
    if commandID != nil {
      guard let previous,
            previous.supportsSavedDestination(variables: openVariables(in: workflow, before: index)) else {
        throw ConfigurationWriter.SaveError.unsupportedOpenCommand
      }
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

  public mutating func setSentKeystrokes(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, keys: [Command.KeyboardSequence.Key],
  ) throws {
    let workflow = try workflow(at: address)
    guard let commandID else {
      let name = "Play Keyboard Shortcuts"
      let command = Command.KeyboardSequence(keys: keys, meta: .init(name: name))
      guard command.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }

      try editWorkflow(at: address) {
        $0.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "keyboardSequence",
          content: .keyboardSequence(command),
        ))
      }
      if workflow.hasExplicitActivation { requiresActivationReview = true }
      return
    }
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let previous = workflow.commands[index].editableKeyboardSequence
    else { throw ConfigurationWriter.SaveError.unsupportedSentKeystrokes }

    let command = Command.KeyboardSequence(keys: keys, meta: previous.meta)
    guard command.isValid else { throw ConfigurationWriter.SaveError.invalidSentKeystrokes }
    guard keys != previous.keys else { return }

    let row = workflow.commands[index]
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
        content: .keyboardSequence(command), legacyPayload: row.legacyPayload,
      )
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public mutating func setInputSource(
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

        let command = Command.InputSource(inputSourceID: inputSourceID, meta: previous.meta)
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

  public struct WorkflowCallTarget: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let groupName: String
    public let configurationName: String
  }

  public func workflowCallTargets(excluding sourceID: String) -> [WorkflowCallTarget] {
    let counts = workflowIDCounts
    return configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.compactMap { workflow in
          guard workflow.id != sourceID, counts[workflow.id] == 1,
                Command.WorkflowCall(workflowID: workflow.id).isValid else { return nil }

          return WorkflowCallTarget(
            id: workflow.id, name: workflow.name, groupName: group.name, configurationName: configuration.name,
          )
        }
      }
    }
  }

  public mutating func setWorkflowCall(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, workflowID: String,
  ) throws {
    let workflow = try workflow(at: address)
    let existing: (index: Int, call: Command.WorkflowCall)?
    if let commandID {
      guard !commandID.isEmpty, let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
        throw ConfigurationWriter.SaveError.unsupportedWorkflowCall
      }

      let row = workflow.commands[index]
      guard row.kind == nil || row.kind == "runWorkflow", case let .runWorkflow(previous) = row.content else {
        throw ConfigurationWriter.SaveError.unsupportedWorkflowCall
      }

      existing = (index, previous)
    } else {
      existing = nil
    }

    let name = "Run Workflow"
    let command = Command.WorkflowCall(workflowID: workflowID, meta: existing?.call.meta ?? .init(name: name))
    guard command.isValid else { throw ConfigurationWriter.SaveError.invalidWorkflowCallTarget }
    guard workflowID != address.workflowID else { throw ConfigurationWriter.SaveError.workflowCallCycle }

    let workflows = Dictionary(grouping: configurations.flatMap(\.groups).flatMap(\.workflows), by: \.id)
    guard workflows[workflowID]?.count == 1 else { throw ConfigurationWriter.SaveError.invalidWorkflowCallTarget }

    // Follow saved references even when disabled so a later enable cannot expose a cycle.
    var path: Set<String> = [address.workflowID]
    var visited: Set<String> = []
    var pending = [(id: workflowID, leaving: false)]
    while let (id, leaving) = pending.popLast() {
      if leaving {
        path.remove(id)
        continue
      }
      guard !path.contains(id) else { throw ConfigurationWriter.SaveError.workflowCallCycle }
      guard visited.insert(id).inserted, let matches = workflows[id], matches.count == 1 else { continue }

      path.insert(id)
      pending.append((id, true))
      for row in matches[0].commands {
        if case let .runWorkflow(call) = row.content, call.isValid {
          pending.append((call.workflowID, false))
        }
      }
    }

    guard existing?.call.workflowID != workflowID else { return }

    try editWorkflow(at: address) { workflow in
      if let existing {
        let row = workflow.commands[existing.index]
        workflow.commands[existing.index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .runWorkflow(command), legacyPayload: row.legacyPayload,
        )
      } else {
        workflow.commands.append(.init(
          id: command.meta.id, name: name, isEnabled: true, kind: "runWorkflow", content: .runWorkflow(command),
        ))
      }
    }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  mutating func appendWorkflow(
    _ workflow: ConfigurationDocument.Workflow, at address: ConfigurationWriter.WorkflowAddress,
    createConfiguration: Bool, createGroup: Bool,
  ) throws {
    if createConfiguration, configurations.isEmpty {
      configurations.append(.init(id: address.configurationID, name: "Default Configuration", groups: []))
    }
    guard let configuration = Self.uniqueIndex(address.configurationID, in: configurations) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    if createGroup, configurations[configuration].groups.isEmpty {
      try appendGroup(id: address.groupID, name: "Workflows", to: address.configurationID)
    }
    guard let group = Self.uniqueIndex(address.groupID, in: configurations[configuration].groups) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    configurations[configuration].groups[group].workflows.append(workflow)
  }

  static func uniqueIndex<T: Identifiable>(_ id: String, in values: [T]) -> Int? where T.ID == String {
    let matches = values.indices.filter { values[$0].id == id }
    return matches.count == 1 ? matches.first : nil
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableRunShortcut: Command.Shortcut? {
    guard !id.isEmpty, kind == nil || kind == "runShortcut",
          case let .shortcut(command) = content, command.isValid,
          canRoundTripLegacyPayload("runShortcut", as: Command.Shortcut.self)
    else { return nil }

    return command
  }

  var editableKeyboardSequence: Command.KeyboardSequence? {
    // Playback is a native v4 command; there is no editable legacy equivalent.
    guard !id.isEmpty, kind == nil || kind == "keyboardSequence",
          case let .keyboardSequence(command) = content, command.layoutPlayback == nil, command.isValid
    else { return nil }

    if let legacyPayload {
      guard kind == "keyboardSequence",
            let envelope = try? JSONSerialization.jsonObject(with: Data(legacyPayload.source.utf8)) as? [String: Any],
            let payload = envelope["keyboardCommand"] as? [String: Any],
            case let .keyboardSequence(original) = ConfigurationReader.parseCommandContent(
              kind: "keyboardCommand",
              payload: payload
            ),
            original.meta == command.meta else { return nil }
    }

    return command
  }

  var editableOpenCommand: Command.Open? {
    guard let command = roundTrippableOpenCommand, command.supportsSavedDestination(variables: []) else { return nil }

    return command
  }

  fileprivate var roundTrippableOpenCommand: Command.Open? {
    guard !id.isEmpty, kind == nil || kind == "openCommand",
          case let .open(command) = content
    else { return nil }

    if let application = command.application, !Command.Open.isBundleIdentifier(application.bundleIdentifier) {
      return nil
    }
    guard canRoundTripLegacyPayload("openCommand", as: Command.Open.self) else { return nil }

    return command
  }

  var editableOpenAppCommand: Command.Application? {
    guard let command = editableApplicationCommand, command.action == .open else { return nil }

    return command
  }

  var editableApplicationCommand: Command.Application? {
    guard !id.isEmpty, kind == nil || kind == "applicationCommand",
          case let .application(command) = content, command.supportsManualExecution,
          canRoundTripLegacyPayload("applicationCommand", as: Command.Application.self)
    else { return nil }

    return command
  }

  internal func canRoundTripLegacyPayload<Payload: Codable>(
    _ key: String, as _: Payload.Type, accepting: (Payload) -> Bool = { _ in true },
  ) -> Bool {
    guard let legacyPayload else { return true }

    // A decoded import may have omitted fields that the editor cannot represent.
    let source = Data(legacyPayload.source.utf8)
    guard let envelope = try? JSONDecoder().decode([String: Payload].self, from: source),
          envelope.count == 1, let payload = envelope[key], accepting(payload),
          let encoded = try? JSONEncoder().encode(envelope)
    else { return false }

    return (try? ConfigurationWriter.canRoundTrip(source, as: encoded)) == true
  }
}

extension ConfigurationDocument.Workflow {
  var hasExplicitActivation: Bool {
    importedKeyboardRoute != nil || reviewedOriginalKeyCode != nil || keyboardActivation != nil ||
      keyboardModeActivation != nil
      || keyboardSequenceActivation != nil || applicationActivationBundleID != nil || applicationCompanionActivation !=
      nil
  }

  static var nextWindow: Self {
    let name = "Next Window"
    return .init(
      id: UUID().uuidString, name: name, isEnabled: true, commands: [.windowFocus(
        .moveFocusToNextWindowGlobal,
        name: name
      )],
    )
  }
}

private extension ConfigurationDocument.CommandRow {
  func duplicate(from workflowID: String) throws -> Self {
    // Legacy payloads may contain identities outside the typed command.
    let isLiteralShell = editableLiteralInlineShell != nil
    guard legacyPayload == nil || isLiteralShell
    else { throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication }

    let rowID = UUID().uuidString
    func rekey(_ metadata: Command.Metadata) -> Command.Metadata {
      var copy = metadata
      copy.id = rowID
      return copy
    }

    func rekey<C: Command.MetaDataProviding>(_ command: C) -> C {
      var copy = command
      copy.meta = rekey(command.meta)
      return copy
    }

    let copy: Content = switch content {
    case let .windowFocus(command): .windowFocus(rekey(command))
    case let .windowTiling(command): .windowTiling(rekey(command))
    case let .windowManagement(command): .windowManagement(rekey(command))
    case let .windowTidy(command): .windowTidy(rekey(command))
    case let .windowSystem(command): .windowSystem(rekey(command))
    case let .navigation(action, metadata): .navigation(action, metadata: rekey(metadata))
    case let .dismissNotification(metadata): .dismissNotification(rekey(metadata))
    case let .openNotification(metadata): .openNotification(rekey(metadata))
    case let .openNotificationDetails(metadata): .openNotificationDetails(rekey(metadata))
    case let .inputSource(command): .inputSource(rekey(command))
    case let .keyboardSequence(command): .keyboardSequence(rekey(command))
    case let .open(command): .open(rekey(command))
    case let .application(command): .application(rekey(command))
    case let .appFocus(command): .appFocus(rekey(command))
    case let .text(command):
      switch command.kind {
      case let .insertText(insertion): .text(.init(kind: .insertText(rekey(insertion))))
      }
    case let .shortcut(command): .shortcut(rekey(command))
    case let .script(command): .script(rekey(command))
    case let .mouse(command): .mouse(rekey(command))
    case let .menuBar(command): .menuBar(rekey(command))
    case let .uiElement(command): .uiElement(rekey(command))
    case let .activateLastApplication(metadata): .activateLastApplication(rekey(metadata))
    case let .repeatLastWorkflow(metadata): .repeatLastWorkflow(rekey(metadata))
    case let .runWorkflow(command) where command.workflowID != workflowID: .runWorkflow(rekey(command))
    case .dock, .showNotificationCenter, .legacyUserMode, .runWorkflow,
         .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
      throw ConfigurationWriter.SaveError.unsupportedWorkflowDuplication
    }
    return .init(
      id: rowID, name: name, isEnabled: isEnabled, kind: kind, content: copy,
      legacyPayload: legacyPayload, inlineShellRevision: isLiteralShell ? UUID() : nil,
    )
  }

  static func windowFocus(_ kind: Command.WindowFocus.Kind, name: String) -> Self {
    let command = Command.WindowFocus(kind: kind, meta: .init(name: name))
    return .init(
      id: command.meta.id, name: name, isEnabled: true, kind: "windowFocusCommand", content: .windowFocus(command),
    )
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableWindowFocus: Command.WindowFocus? {
    guard !id.isEmpty, kind == nil || kind == "windowFocusCommand",
          case let .windowFocus(command) = content, command.kind.isSupportedManually,
          canRoundTripLegacyPayload("windowFocusCommand", as: Command.WindowFocus.self)
    else { return nil }

    return command
  }
}
