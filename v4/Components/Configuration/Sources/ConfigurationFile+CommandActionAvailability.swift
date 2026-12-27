import Foundation

public extension ConfigurationFile {
  struct CommandActionAvailability: Sendable {
    public let duplicable: Set<String>
    public let toggleable: Set<String>

    public init() { self.init(duplicable: [], toggleable: []) }

    fileprivate init(duplicable: Set<String>, toggleable: Set<String>) {
      self.duplicable = duplicable
      self.toggleable = toggleable
    }
  }

  func commandActionAvailability(at address: ConfigurationWriter.WorkflowAddress) -> CommandActionAvailability {
    guard !Task.isCancelled, let workflow = try? workflow(at: address) else { return .init() }

    let evidence: WorkspaceEvidenceRecord?
    do {
      evidence = try workflow.workspaceEvidenceRecord()
      _ = try workflow.protectedCommandIdentities()
    } catch {
      return .init()
    }
    let evidenceIndex = evidence?.index
    let rows = workflow.commands
    var counts: [String: Int] = [:]
    for row in rows { counts[row.id, default: 0] += 1 }
    let hasUIChain = Self.canEditUIElements(in: rows)
    let isMenuSelection = Self.isMenuSelectionChain(rows)
    var duplicable = Set<String>()
    var toggleable = Set<String>()
    for (index, row) in rows.enumerated() {
      guard !Task.isCancelled else { return .init() }
      guard !row.id.isEmpty, counts[row.id] == 1 else { continue }

      // Inserting before retained Workspace evidence changes its protected position.
      if index >= (evidenceIndex ?? 0), Self.canDuplicate(row, in: workflow.id, hasUIChain: hasUIChain) {
        duplicable.insert(row.id)
      }
      let enabling = !row.isEffectivelyEnabled
      if index != evidenceIndex,
         (try? Self.checkCommandToggle(row, enabling: enabling, isMenuSelection: isMenuSelection)) != nil,
         preservesProtectedIdentity(row, enabling: enabling, in: workflow) {
        toggleable.insert(row.id)
      }
    }
    return .init(duplicable: duplicable, toggleable: toggleable)
  }
}

extension ConfigurationFile {
  private typealias CommandRow = ConfigurationDocument.CommandRow

  static func checkCommandDuplication(
    _ row: ConfigurationDocument.CommandRow, hasUIChain: @autoclosure () -> Bool,
  ) throws {
    guard !row.hasConflictingIdentity else { throw ConfigurationWriter.SaveError.commandNotFound }

    if hasUIChain() || row.editableButtonPredicate != nil {
      throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow
    }
    if case .uiElement = row.content { throw ConfigurationWriter.SaveError.uiElementRequiresEmptyWorkflow }
  }

  private static func canDuplicate(_ row: CommandRow, in workflowID: String, hasUIChain: Bool) -> Bool {
    // An empty probe ID is distinct from the existing ID and avoids generating a real command identity.
    guard (try? checkCommandDuplication(row, hasUIChain: hasUIChain)) != nil,
          let (content, _) = try? row.duplicatedContent(from: workflowID, rowID: "") else { return false }

    return (content.commandMetadata?.id ?? "").isEmpty
  }

  static func checkCommandToggle(
    _ row: ConfigurationDocument.CommandRow, enabling: Bool, isMenuSelection: @autoclosure () -> Bool,
  ) throws {
    if case .unresolvedUserMode = row.content { throw ConfigurationWriter.SaveError.unsupportedSource }
    if case .unresolvedCommandLine = row.content { throw ConfigurationWriter.SaveError.unsupportedSource }

    if enabling, row.isDisabledCustomPoint { throw ConfigurationWriter.SaveError.unsupportedSource }

    if enabling, case let .script(script) = row.content,
       script.shellExecution?.isTemplate == true || (row.requiresFileInterpreter && !script.meta.isEnabled) ||
       isMenuSelection() {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }
  }

  func toggledCommand(
    _ row: ConfigurationDocument.CommandRow, enabling: Bool, in workflow: ConfigurationDocument.Workflow,
  ) -> ConfigurationDocument.CommandRow {
    let content = enabling ? row.content.enablingMetadata() : row.content
    var digest = row.keyboardScriptDigest
    if schemaVersion == 1, row.pinnedShell != nil,
       workflow.importedKeyboardRoute != nil || workflow.hasSingleLegacyChord,
       case let .script(script) = content {
      digest = ConfigurationDocument.CommandRow.scriptDigest(script)
    }
    return .init(
      id: row.id, name: row.name, isEnabled: enabling, kind: row.kind,
      content: content, legacyPayload: row.legacyPayload, inlineShellRevision: row.inlineShellRevision,
      keyboardScriptDigest: digest,
    )
  }

  private func preservesProtectedIdentity(
    _ row: CommandRow, enabling: Bool, in workflow: ConfigurationDocument.Workflow,
  ) -> Bool {
    guard row.hasConflictingIdentity else { return true }

    let updated = toggledCommand(row, enabling: enabling, in: workflow)
    guard updated.hasConflictingIdentity, !row.needsInlineShellRevision(enabling: enabling) else { return false }

    let original = try? ConfigurationDocument.Workflow.encodeProtectedCommands([row])
    return original != nil && original == (try? ConfigurationDocument.Workflow.encodeProtectedCommands([updated]))
  }
}

extension ConfigurationDocument.CommandRow {
  func needsInlineShellRevision(enabling: Bool) -> Bool {
    enabling && legacyPayload == nil && inlineShellRevision == nil && editableLiteralInlineShell != nil
  }
}
