import Commands
import Foundation

/// The v4-owned, editable on-disk model.
public struct ConfigurationFile: Codable, Sendable {
  public static let currentVersion = 1

  public let schemaVersion: Int
  public var configurations: [ConfigurationDocument.Configuration]
  public var requiresActivationReview: Bool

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
    let originalName = configurations[configuration].groups[group].workflows[workflow].name
    try edit(&configurations[configuration].groups[group].workflows[workflow])
    let updatedName = configurations[configuration].groups[group].workflows[workflow].name
    if updatedName != originalName, updatedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw ConfigurationWriter.SaveError.invalidName
    }
  }

  func workflow(at address: ConfigurationWriter.WorkflowAddress) throws -> ConfigurationDocument.Workflow {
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

  public mutating func setWorkflowEnabled(_ isEnabled: Bool, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard workflow.isEnabled != isEnabled else { return }

    try editWorkflow(at: address) { $0.isEnabled = isEnabled }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public mutating func removeCommand(_ commandID: String, at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
      throw ConfigurationWriter.SaveError.commandNotFound
    }

    try editWorkflow(at: address) { $0.commands.remove(at: index) }
    if workflow.hasExplicitActivation { requiresActivationReview = true }
  }

  public mutating func setWindowFocus(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, kind: Command.WindowFocus.Kind,
  ) throws {
    guard let name = kind.editorName else { throw ConfigurationWriter.SaveError.unsupportedWindowFocus }

    var needsReview = false
    try editWorkflow(at: address) { workflow in
      if let commandID {
        guard let index = Self.uniqueIndex(commandID, in: workflow.commands) else {
          throw ConfigurationWriter.SaveError.unsupportedWindowFocus
        }

        let row = workflow.commands[index]
        guard row.kind == nil || row.kind == "windowFocusCommand",
              case var .windowFocus(command) = row.content, command.kind.editorName != nil
        else { throw ConfigurationWriter.SaveError.unsupportedWindowFocus }
        guard command.kind != kind else { return }

        command.kind = kind
        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .windowFocus(command), legacyPayload: row.legacyPayload,
        )
      } else {
        workflow.commands.append(.windowFocus(kind, name: name))
      }
      needsReview = workflow.hasExplicitActivation
    }
    if needsReview { requiresActivationReview = true }
  }

  public mutating func setCommandText(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, input: String,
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
        guard previous.input != input else { return }

        let insertion = Command.Text.Insertion(
          input: input, mode: previous.mode, actions: previous.actions, meta: previous.meta,
        )
        guard !input.isEmpty, insertion.isValid else { throw ConfigurationWriter.SaveError.invalidCommandText }

        workflow.commands[index] = .init(
          id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
          content: .text(.init(kind: .insertText(insertion))), legacyPayload: row.legacyPayload,
        )
      } else {
        let name = "Insert Text"
        let insertion = Command.Text.Insertion(input: input, meta: .init(name: name))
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
      configurations[configuration].groups.append(.init(
        id: address.groupID, name: "Workflows", symbol: "folder", color: "#5783D0", isEnabled: true, workflows: [],
      ))
    }
    guard let group = Self.uniqueIndex(address.groupID, in: configurations[configuration].groups) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    configurations[configuration].groups[group].workflows.append(workflow)
  }

  private static func uniqueIndex<T: Identifiable>(_ id: String, in values: [T]) -> Int? where T.ID == String {
    let matches = values.indices.filter { values[$0].id == id }
    return matches.count == 1 ? matches.first : nil
  }
}

extension ConfigurationDocument.Workflow {
  fileprivate var hasExplicitActivation: Bool {
    keyboardActivation != nil || keyboardModeActivation != nil
      || keyboardSequenceActivation != nil || applicationActivationBundleID != nil
  }

  static var nextWindow: Self {
    let name = "Next Window"
    return .init(
      id: UUID().uuidString, name: name, isEnabled: true, commands: [.windowFocus(.moveFocusToNextWindowGlobal, name: name)],
    )
  }
}

private extension ConfigurationDocument.CommandRow {
  static func windowFocus(_ kind: Command.WindowFocus.Kind, name: String) -> Self {
    let command = Command.WindowFocus(kind: kind, meta: .init(name: name))
    return .init(
      id: command.meta.id, name: name, isEnabled: true, kind: "windowFocusCommand", content: .windowFocus(command),
    )
  }
}

private extension Command.WindowFocus.Kind {
  var editorName: String? {
    switch self {
    case .moveFocusToNextWindowGlobal: "Next Window"
    case .moveFocusToPreviousWindowGlobal: "Previous Window"
    default: nil
    }
  }
}
