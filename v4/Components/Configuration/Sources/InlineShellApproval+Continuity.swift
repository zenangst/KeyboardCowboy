import Commands
import Foundation

extension InlineShellApproval {
  /// Execution inputs, projected independent of the selected command's source revision.
  struct EditorExecutionContext: Encodable {
    let version = 1
    let schemaVersion: Int
    let configuration: ConfigurationDocument.Configuration
    let calledWorkflows: [ConfigurationDocument.Configuration]
    let policy: String
    let shebang: Data?
    // The versioned literal runner takes no caller arguments and derives these values from the focused document.
    let documentVariables: [String]
    let route: ConfigurationFile.ImportedKeyboardRoute?
    let relatedRoutes: [String: ConfigurationFile.ImportedKeyboardRoute]?
    let reservedLeaves: [ConfigurationFile.ImportedKeyboardRoute.Key]
    let keyboardLayerSource: UInt16?
  }

  static func editorExecutionContext(
    for review: Review, in document: ConfigurationDocument, keyboard: ReviewContext?,
  ) throws -> Data? {
    let key = review.grant.key
    guard let file = document.file,
          let index = ConfigurationFile.uniqueIndex(key.configuration, in: file.configurations)
    else { return nil }

    var configuration = file.configurations[index]
    guard let index = ConfigurationFile.uniqueIndex(key.group, in: configuration.groups) else { return nil }

    var group = configuration.groups[index]
    guard let index = ConfigurationFile.uniqueIndex(key.workflow, in: group.workflows) else { return nil }

    var workflow = group.workflows[index]
    guard let dependencies = calledWorkflows(from: workflow, in: file),
          normalizeShell(
            in: &workflow, commandID: key.command, schemaVersion: file.schemaVersion, keyboard: keyboard != nil,
          )
    else { return nil }

    workflow.name = ""
    group.name = ""
    group.symbol = ""
    group.color = ""
    group.workflows = [workflow]
    configuration.groups = [group]
    let bytes = Data(review.source.utf8)
    let shebang = bytes.starts(with: [35, 33]) ? Data(bytes.prefix { $0 != 10 }) : nil
    let variables = Command.ContextVariable.referenced(inShell: review.source)
      .map(\.rawValue)
      .sorted()
    let roots = Set((review.binding?.keys.prefix(1).map(\.signature) ?? []) +
      (review.binding?.guardedPrecedingKeys?.map(\.signature) ?? []))
    let relatedRoutes = keyboard?.routes.filter { _, route in
      route.keys.first.map { roots.contains($0.signature) } == true
    }
    let projection = EditorExecutionContext(
      schemaVersion: file.schemaVersion, configuration: configuration, calledWorkflows: dependencies,
      policy: review.grant.policy, shebang: shebang,
      documentVariables: variables, route: review.binding, relatedRoutes: relatedRoutes,
      reservedLeaves: review.reservedLeaves, keyboardLayerSource: keyboard == nil ? nil : file.migratedLayerSource,
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(projection)
  }

  private static func calledWorkflows(
    from workflow: ConfigurationDocument.Workflow, in file: ConfigurationFile,
  ) -> [ConfigurationDocument.Configuration]? {
    func targets(of workflow: ConfigurationDocument.Workflow) -> [String] {
      workflow.commands.compactMap { row in
        guard row.isEffectivelyEnabled, case let .runWorkflow(call) = row.content else { return nil }

        return call.workflowID
      }
    }
    var pending = targets(of: workflow)
    guard !pending.isEmpty else { return [] }

    let workflows = Dictionary(grouping: file.configurations.flatMap(\.groups).flatMap(\.workflows), by: \.id)
    var called: Set<String> = []
    while let id = pending.popLast() {
      guard called.insert(id).inserted else { continue }
      guard id != workflow.id, let matches = workflows[id], matches.count == 1 else { return nil }

      pending.append(contentsOf: targets(of: matches[0]))
    }
    return file.configurations.compactMap { original in
      var configuration = original
      configuration.groups = original.groups.compactMap { original in
        var group = original
        group.workflows = original.workflows.filter { called.contains($0.id) }
        return group.workflows.isEmpty ? nil : group
      }
      return configuration.groups.isEmpty ? nil : configuration
    }
  }

  private static func normalizeShell(
    in workflow: inout ConfigurationDocument.Workflow, commandID: String, schemaVersion: Int, keyboard: Bool,
  ) -> Bool {
    guard let index = ConfigurationFile.uniqueIndex(commandID, in: workflow.commands) else { return false }

    let row = workflow.commands[index]
    let refreshesPin = schemaVersion == ConfigurationFile.currentVersion && row.pinnedShell?.shellExecution == .shell &&
      (workflow.importedKeyboardRoute != nil || workflow.hasSingleLegacyChord)
    guard case var .script(script) = row.content, case .inline = script.source, row.migrationReview == nil,
          row.migratedShellClaimDigest == nil, !keyboard || row.keyboardScriptDigest == nil || refreshesPin
    else { return false }

    script.source = .inline("")
    workflow.commands[index] = .init(
      id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(script),
      legacyPayload: row.legacyPayload, keyboardScriptDigest: refreshesPin ? nil : row.keyboardScriptDigest,
    )
    return true
  }
}
