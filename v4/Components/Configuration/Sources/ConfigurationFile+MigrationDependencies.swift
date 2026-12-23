public extension ConfigurationFile {
  /// Only complete, unambiguous leaves can release callers. Disabled steps still belong to the plan.
  var incompleteMigrationWorkflowIDs: Set<String> {
    let modes = legacyUserModeIDs
    let workflows = configurations.flatMap { configuration in
      configuration.groups.flatMap(\.workflows).map { ($0, modes[configuration.id]) }
    }
    let counts = workflowIDCounts
    var pending = [String: Int]()
    var callers = [String: [String]]()
    var complete = [String]()
    for (workflow, ids) in workflows {
      let id = workflow.id
      guard !id.isEmpty, counts[id] == 1, workflow.commands.allSatisfy({ $0.isNativeMigrationRow(modeIDs: ids) }),
            Set(workflow.commands.map(\.id)).count == workflow.commands.count else { continue }

      var dependencies = 0
      for row in workflow.commands {
        guard case let .runWorkflow(call) = row.content else { continue }

        dependencies += 1
        if call.isValid { callers[call.workflowID, default: []].append(id) }
      }
      pending[id] = dependencies
      if dependencies == 0 { complete.append(id) }
    }

    var unresolved = Set(workflows.map(\.0.id))
    while let id = complete.popLast() {
      unresolved.remove(id)
      for caller in callers[id] ?? [] {
        pending[caller]? -= 1
        if pending[caller] == 0 { complete.append(caller) }
      }
    }
    return unresolved
  }
}

private extension ConfigurationDocument.CommandRow {
  func isNativeMigrationRow(modeIDs: Set<String>?) -> Bool {
    guard !id.isEmpty, !hasConflictingIdentity, legacyPayload == nil, retiredCommandName == nil else { return false }

    switch content {
    case let .userMode(_, id, _): return editableUserMode != nil && modeIDs?.contains(id) == true
    case .mouse: return editableMouseClick != nil
    case let .script(script) where script.shellExecution == .selectionTemplate:
      guard let shell = editableShellSource else { return false }

      return ConfigurationFile.isSelectionTemplate(shell.source) && keyboardScriptDigest == nil
    case .unsupported, .invalid, .legacyUserMode: return false
    default: return true
    }
  }
}
