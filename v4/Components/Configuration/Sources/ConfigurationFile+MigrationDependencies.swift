public extension ConfigurationFile {
  /// Only complete, unambiguous leaves can release callers. Disabled steps still belong to the plan.
  var incompleteMigrationWorkflowIDs: Set<String> {
    let modes = legacyUserModeIDs
    let workflows = configurations.flatMap { configuration in
      configuration.groups.flatMap(\.workflows).map { ($0, modes[configuration.id]) }
    }
    let counts = workflowIDCounts
    let unavailable = fileInterpreterWorkflowIDs
    var pending = [String: Int]()
    var callers = [String: [String]]()
    var complete = [String]()
    for (workflow, ids) in workflows {
      let id = workflow.id
      guard !id.isEmpty, counts[id] == 1,
            workflow.commands.allSatisfy({ workflow.isNativeMigrationRow($0, modeIDs: ids) }),
            Set(workflow.commands.map(\.id)).count == workflow.commands.count else { continue }

      var dependencies = 0
      for row in workflow.commands {
        guard case let .runWorkflow(call) = row.content else { continue }

        dependencies += 1
        if call.isValid, !unavailable.contains(call.workflowID) { callers[call.workflowID, default: []].append(id) }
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

  internal var fileInterpreterWorkflowIDs: Set<String> {
    Set(configurations.flatMap(\.groups)
      .flatMap(\.workflows)
      .filter { $0.commands.contains(where: \.requiresFileInterpreter) }
      .map(\.id))
  }
}

extension ConfigurationDocument.Workflow {
  func blockingCommandIDs(
    modeIDs: Set<String>?, counts: [String: Int], withheld: Set<String>, unavailable: Set<String> = [],
  ) -> [String]? {
    guard withheld.contains(id) else { return nil }

    let occurrences = Dictionary(grouping: commands, by: \.id)
    return commands.filter { command in
      guard isNativeMigrationRow(command, modeIDs: modeIDs), occurrences[command.id]?.count == 1 else { return true }
      guard case let .runWorkflow(call) = command.content else { return false }

      return !call.isValid || counts[call.workflowID] != 1 || withheld.contains(call.workflowID)
        || unavailable.contains(call.workflowID)
    }
    .map(\.id)
  }

  fileprivate func isNativeMigrationRow(_ row: ConfigurationDocument.CommandRow, modeIDs: Set<String>?) -> Bool {
    // Storage only. The unresolved menu → AX → key handoff still blocks the entire workflow.
    if row.isDisabledCustomPoint {
      return hasDisabledPointHandoff && commands.last?.id == row.id && row.inlineShellRevision == nil &&
        row.keyboardScriptDigest == nil && row.migrationReview == nil
    }

    // V3 can disable the mode even when the static text was not found.
    if commands.count == 2, commands[0].id == row.id, case let .uiElement(match) = row.content,
       match.role == .staticText, case .userMode(.disable, _, _) = commands[1].content { return false }

    // A standalone match cannot establish the destination after Open or a menu transition.
    if commands.count >= 3, commands[1].id == row.id, case let .uiElement(match) = row.content {
      if case .application = commands[0].content, case .activateLastApplication = commands[2].content { return false }
      if case .menuBar = commands[0].content, match.role == .wildcard, match.property == .identifier,
         case .keyboardSequence = commands[2].content { return false }
    }

    // A wildcard after a right click has no receipt tying its target to the menu that click opened.
    if case let .uiElement(match) = row.content, match.role == .wildcard,
       match.property == .title || match.property == .identifier,
       commands.prefix(while: { $0.id != row.id }).contains(where: {
         if case let .mouse(mouse) = $0.content, case .rightClick = mouse.kind { return true }
         return false
       }) { return false }

    if row.requiresFileInterpreter {
      guard !row.id.isEmpty, row.kind == "scriptCommand", row.inlineShellRevision == nil,
            row.keyboardScriptDigest == nil, row.migrationReview == nil,
            let shell = row.editableShellSource, shell.command.meta.variableName == nil,
            shell.command.meta.delay == nil else { return false }

      if !shell.command.meta.isEnabled {
        return row.isEnabled == false && commands.count == 3 && commands.last?.id == row.id &&
          commands[0].isEffectivelyEnabled && commands[1].isEffectivelyEnabled &&
          execution == "concurrent" && commands[0].editableUserMode?.action == .toggle &&
          commands[1].editableUserMode?.action == .disable &&
          commands[0].editableUserMode?.modeID != commands[1].editableUserMode?.modeID
      }
      return !isEnabled && !hasExplicitActivation && execution == "serial" && commands.count == 1
    }
    return row.isNativeMigrationRow(modeIDs: modeIDs)
  }
}

fileprivate extension ConfigurationDocument.CommandRow {
  func isNativeMigrationRow(modeIDs: Set<String>?) -> Bool {
    guard !id.isEmpty, !hasConflictingIdentity, legacyPayload == nil, retiredCommandName == nil else { return false }

    switch content {
    case let .userMode(_, id, _): return editableUserMode != nil && modeIDs?.contains(id) == true
    case .mouse: return editableMouseClick != nil
    case let .script(script) where script.kind == .appleScript(variant: .jxa): return editableInlineJXA != nil
    case let .script(script) where script.shellExecution?.isTemplate == true:
      guard let shell = editableShellSource, !script.meta.isEnabled, keyboardScriptDigest == nil else { return false }

      return ConfigurationFile.templateKind(shell.source) == script.shellExecution
    case .unsupported, .invalid, .legacyUserMode: return false
    default: return true
    }
  }
}
