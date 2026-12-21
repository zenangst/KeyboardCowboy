import ApplicationCatalog
import Commands
import Foundation
import KeyCodeSystem

public extension ConfigurationFile {
  struct WorkflowCallTarget: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let groupName: String
    public let configurationName: String
  }

  func workflowCallTargets(excluding sourceID: String) -> [WorkflowCallTarget] {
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

  mutating func setWorkflowCall(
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

    try validateCall(from: address.workflowID, to: workflowID)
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

  private func validateCall(from source: String, to workflowID: String) throws {
    guard workflowID != source else { throw ConfigurationWriter.SaveError.workflowCallCycle }

    let workflows = Dictionary(grouping: configurations.flatMap(\.groups).flatMap(\.workflows), by: \.id)
    guard workflows[workflowID]?.count == 1 else { throw ConfigurationWriter.SaveError.invalidWorkflowCallTarget }

    // Follow saved references even when disabled so a later enable cannot expose a cycle.
    var path: Set<String> = [source]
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
  }
}
