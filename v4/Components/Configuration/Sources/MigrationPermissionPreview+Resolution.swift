import Commands
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import ScriptingFeature

extension MigrationPermissionPreview {
  struct Stores {
    let manual: [InlineShellApproval.Key: InlineShellApproval.Grant]
    let keyboard: [InlineShellApproval.Key: InlineShellApproval.Grant]

    init(manual: Data?, keyboard: Data?) throws {
      self.manual = try Self.index(manual)
      self.keyboard = try Self.index(keyboard)
    }

    subscript(kind: Kind, key: InlineShellApproval.Key) -> InlineShellApproval.Grant? {
      (kind == .manual ? manual : keyboard)[key]
    }

    private static func index(_ bytes: Data?) throws -> [InlineShellApproval.Key: InlineShellApproval.Grant] {
      try Dictionary(uniqueKeysWithValues: InlineShellApproval.grants(from: bytes).map { ($0.key, $0) })
    }
  }

  struct Snapshot {
    let location: ConfigurationLocation
    let file: ConfigurationFile
    let context: InlineShellApproval.ReviewContext
    let workflowCounts: [String: Int]

    init(
      _ document: ConfigurationDocument, at location: ConfigurationLocation,
      layout: KeyCodeSystem.Layout.ShortcutLookup, includeKeyboard: Bool,
    ) throws {
      guard let file = document.file, let context = InlineShellApproval.ReviewContext(
        document: document, layout: layout, includeKeyboard: includeKeyboard,
      ) else { throw Failure.invalidMigration }

      self.location = location
      self.file = file
      self.context = context
      workflowCounts = file.workflowIDCounts
    }

    func subjects(_ stores: Stores, keyboardBytes: Data?) throws -> [(id: Address, disclosure: Disclosure)] {
      let effective = try keyboardBytes.map {
        try InlineShellApproval.completeFamilies(in: InlineShellApproval.keyboardGrants(
          Array(stores.keyboard.values), at: location, bytes: $0, context: context,
        ))
      } ?? [:]

      let manualSubjects = try stores.manual.values.compactMap { grant -> (Address, Disclosure)? in
        try Task.checkCancellation()
        let id = address(grant.key, kind: .manual)
        guard !file.requiresActivationReview, let target = target(for: id),
              target.manualPlan?.literalInlineShellCommandIDsRequiringApproval.contains(id.commandID) == true,
              let review = manualReview(for: id),
              InlineShellApproval.storedGrantMatches(grant, review: review, documentDigest: context.documentDigest),
              InlineShellApproval.externalFilesAreCurrent(review) else { return nil }

        return (id, disclose(review, target: target, id: id, stored: grant))
      }
      let keyboardSubjects = try stores.keyboard.values.compactMap { grant -> (Address, Disclosure)? in
        try Task.checkCancellation()
        let id = address(grant.key, kind: .keyboard)
        guard let review = effective[id.workflow.workflowID], review.grant == grant,
              let target = target(for: id), InlineShellApproval.externalFilesAreCurrent(review) else { return nil }

        return (id, disclose(review, target: target, id: id, stored: grant))
      }
      return (manualSubjects + keyboardSubjects).sorted { lhs, rhs in
        let lhs = lhs.0
        let rhs = rhs.0
        return (lhs.kind.rawValue, lhs.workflow.configurationID, lhs.workflow.groupID, lhs.workflow.workflowID,
                lhs.commandID) <
          (rhs.kind.rawValue, rhs.workflow.configurationID, rhs.workflow.groupID, rhs.workflow.workflowID,
           rhs.commandID)
      }
    }

    func disclosure(for id: Address, stores: Stores, family: Family?) -> Disclosure? {
      if id.kind == .keyboard, context.routes[id.workflow.workflowID] == nil { return nil }

      guard let target = target(for: id) else { return nil }

      let review: InlineShellApproval.Review? = switch id.kind {
      case .keyboard: family == nil ? keyboardReview(id.workflow, commandID: id.commandID)
        : family?.reviews[id.workflow.workflowID]
      case .manual: target.manualPlan?.literalInlineShellCommandIDsRequiringApproval.contains(id.commandID) == true
        ? manualReview(for: id) : nil
      }
      return review.map { disclose($0, target: target, id: id, stored: stores[id.kind, $0.grant.key]) }
    }

    func keyboardReview(
      _ address: ConfigurationWriter.WorkflowAddress, commandID: String,
    ) -> InlineShellApproval.Review? {
      InlineShellApproval.keyboardReview(at: location, workflow: address, commandID: commandID, context: context)
    }

    func compiledDependency(for id: Address) -> ExternalRevision? {
      guard let path = target(for: id)?.command.permissionCompiledPath else { return nil }

      return ExternalRevision(path: path, snapshot: try? AppleScript.CompiledFileSnapshot(at: path))
    }

    private func address(_ key: InlineShellApproval.Key, kind: Kind) -> Address {
      Address(location: location.url.standardizedFileURL,
              workflow: .init(configurationID: key.configuration, groupID: key.group, workflowID: key.workflow),
              commandID: key.command, kind: kind)
    }

    private func manualReview(for id: Address) -> InlineShellApproval.Review? {
      // The snapshot context has already checked for duplicate JSON keys in these exact bytes.
      InlineShellApproval.makeReview(
        in: context.document, at: location, workflow: id.workflow, commandID: id.commandID,
        documentDigest: context.documentDigest,
      )
    }

    private func target(for id: Address) -> Target? {
      let address = id.workflow
      guard workflowCounts[address.workflowID] == 1, let workflow = try? file.workflow(at: address),
            workflow.isEnabled, workflow.id.utf8.elementsEqual(address.workflowID.utf8),
            let configuration = file.configurations.first(where: {
              $0.id.utf8.elementsEqual(address.configurationID.utf8)
            }),
            let group = configuration.groups.first(where: { $0.id.utf8.elementsEqual(address.groupID.utf8) }),
            group.isEnabled, let index = ConfigurationFile.uniqueIndex(id.commandID, in: workflow.commands),
            Set(workflow.commands.map(\.id)).count == workflow.commands.count else { return nil }

      let command = workflow.commands[index]
      guard command.isEffectivelyEnabled, command.id.utf8.elementsEqual(id.commandID.utf8) else { return nil }

      let scopeID = group.applicationScope?.id ?? group.rule?.archivedGroupScope?.id
      return Target(configuration: configuration.name, group: group.name, workflow: workflow, command: command,
                    scope: id.kind == .keyboard ? group.applicationRule : nil,
                    scopeID: id.kind == .keyboard ? scopeID : nil,
                    manualPlan: id.kind == .manual ? file.executionSupport(for: workflow) : nil)
    }

    private func disclose(
      _ review: InlineShellApproval.Review, target: Target, id: Address, stored: InlineShellApproval.Grant?,
    ) -> Disclosure {
      let effects = target.effects(for: review)
      let ownFiles = [review.compiledAppleScript].compactMap(\.self)
      let peers = target.manualPlan?.literalInlineShellCommandIDsRequiringApproval.filter { $0 != id.commandID } ?? []
      let peerReviews = peers.compactMap { commandID in
        manualReview(for: Address(location: id.location, workflow: id.workflow, commandID: commandID, kind: .manual))
      }
      let files = ownFiles + peerReviews.compactMap(\.compiledAppleScript) + review.siblingFiles
      let behavior: Behavior? = if target.hasUnprovenCalls || peerReviews.count != peers.count {
        nil
      } else {
        Behavior(review: review, target: target, effects: effects, files: files, peerReviews: peerReviews)
      }
      let matches = InlineShellApproval.storedGrantMatches(
        stored, review: review, documentDigest: context.documentDigest,
      )
      let receipt = if matches, let stored, stored.durableID != nil { stored } else { review.grant }
      return Disclosure(
        configurationName: target.configuration, groupName: target.group,
        workflowName: target.workflow.name, commandName: target.command.name,
        source: review.source, usesLegacyDirectShell: review.usesLegacyDirectShell,
        executableShellArguments: review.executableShellArguments, isInlineJXA: review.isInlineJXA,
        shortcutID: review.shortcutID, compiledAppleScript: review.compiledAppleScript,
        binding: review.binding, savedKeyboardBinding: target.savedKeyboardBinding, keyboardScopeID: target.scopeID,
        copyHandoff: review.copyHandoff, reservedLeaves: review.reservedLeaves,
        orderedEffects: effects, execution: target.workflow.execution,
        preventsReplay: target.workflow.preventsReplay == true,
        existingReceiptMatches: matches,
        receipt: receipt, behavior: behavior, files: files,
      )
    }
  }

  struct Target {
    let configuration: String
    let group: String
    let workflow: ConfigurationDocument.Workflow
    let command: ConfigurationDocument.CommandRow
    let scope: ConfigurationFile.GroupApplicationRule?
    let scopeID: String?
    let manualPlan: ConfigurationDocument.Workflow.ExecutionSupport?

    var savedKeyboardBinding: KeyboardTriggers.Binding? {
      scope == nil ? nil : try? workflow.resolvedKeyboardBinding()
    }

    var hasUnprovenCalls: Bool {
      guard case let .steps(steps) = manualPlan else { return false }

      return steps.contains { if case .runWorkflow = $0 { true } else { false } }
    }

    func effects(for review: InlineShellApproval.Review) -> [ConfigurationDocument.CommandRow.Content] {
      if let handoff = review.copyHandoff {
        return [.script(handoff.start), .keyboardSequence(handoff.copy), .script(handoff.finish)]
      }
      if let pair = review.binding?.applicationScript { return [.application(pair.application), .script(pair.script)] }
      if review.isKeyboardAppleScript, let script = command.originalInlineAppleScript { return [.script(script)] }

      return workflow.commands.filter(\.isEffectivelyEnabled).map(\.content)
    }
  }

  struct Behavior: Equatable, Sendable {
    let invocation: Invocation
    let peers: [Invocation]
    let effects: Data
    let binding: ConfigurationFile.ImportedKeyboardRoute?
    let savedKeyboardBinding: KeyboardTriggers.Binding?
    let keyboardScope: ConfigurationFile.GroupApplicationRule?
    let keyboardScopeID: Data?
    let reservedLeaves: [ConfigurationFile.ImportedKeyboardRoute.Key]
    let execution: String?
    let preventsReplay: Bool
    let handoffArguments: [String]?
    let handoffLayout: Data?
    let files: Set<ExternalRevision>

    init?(
      review: InlineShellApproval.Review, target: Target, effects: [ConfigurationDocument.CommandRow.Content],
      files: [AppleScript.CompiledFileSnapshot], peerReviews: [InlineShellApproval.Review],
    ) {
      let normalized = effects.map { effect -> ConfigurationDocument.CommandRow.Content in
        switch effect {
        case var .script(script):
          // The canonical review supplies the invocation semantics separately from this storage field.
          script.shellExecution = nil
          return .script(script)
        case let .inputSource(command):
          return .inputSource(.init(inputSourceID: command.inputSourceID, meta: command.meta))
        default:
          return effect
        }
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      guard let effects = try? encoder.encode(normalized) else { return nil }

      self.effects = effects
      invocation = Invocation(review)
      peers = peerReviews.map(Invocation.init)
      binding = review.binding
      savedKeyboardBinding = target.savedKeyboardBinding
      keyboardScope = target.scope
      keyboardScopeID = target.scopeID.map { Data($0.utf8) }
      reservedLeaves = review.reservedLeaves
      execution = target.workflow.execution
      preventsReplay = target.workflow.preventsReplay == true
      handoffArguments = review.copyHandoff?.arguments
      handoffLayout = review.copyHandoff?.layout.fingerprint
      self.files = Set(files.map(ExternalRevision.init))
    }
  }

  struct Invocation: Equatable, Sendable {
    let source: Data
    let nonce: UUID?
    let policy: String
    let usesLegacyDirectShell: Bool
    let executableShellArguments: [String]?
    let shortcutID: UUID?

    init(_ review: InlineShellApproval.Review) {
      source = Data(review.source.utf8)
      nonce = review.grant.nonce
      let policy = InlineShellApproval.ordinaryGrant(for: review).policy
      self.policy = review.binding == nil && policy.hasPrefix("native/") ? String(policy.dropFirst(7)) : policy
      usesLegacyDirectShell = review.usesLegacyDirectShell
      executableShellArguments = review.executableShellArguments
      shortcutID = review.shortcutID
    }
  }

  struct ExternalRevision: Hashable, Sendable {
    let path: String
    let bytes: Data?
    var url: URL { URL(filePath: path) }
    var isCurrent: Bool { (try? AppleScript.CompiledFileSnapshot(at: path).bytes) == bytes }

    init(_ snapshot: AppleScript.CompiledFileSnapshot) {
      path = snapshot.path
      bytes = snapshot.bytes
    }

    init(path: String, snapshot: AppleScript.CompiledFileSnapshot?) {
      self.path = path
      bytes = snapshot?.bytes
    }
  }
}

extension MigrationPermissionPreview.Row {
  func matches(_ other: Self) -> Bool {
    id == other.id && classification == other.classification && original.matches(other.original) &&
      (pending?.matches(other.pending) ?? (other.pending == nil)) &&
      (projected?.matches(other.projected) ?? (other.projected == nil)) && dependencies == other.dependencies
  }
}

private extension MigrationPermissionPreview.Disclosure {
  func matches(_ other: Self?) -> Bool {
    guard let other else { return false }

    return receipt == other.receipt && behavior == other.behavior &&
      existingReceiptMatches == other.existingReceiptMatches
  }
}
