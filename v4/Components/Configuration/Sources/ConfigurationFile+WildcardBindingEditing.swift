import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationFile {
  /// Fixed chords only. The terminal `Any Key` is never part of the editable input.
  func wildcardBindingPrefix(
    at address: ConfigurationWriter.WorkflowAddress, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord]? {
    guard let original = try? wildcardBinding(at: address, layout: layout) else { return nil }

    if original.isActive {
      let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      guard (try? checkWildcardNeighbors(
        address, signatures: original.signatures, compiler: compiler, scope: original.scope,
      )) != nil else { return nil }
    }
    return original.prefix
  }

  mutating func setWildcardBindingPrefix(
    at address: ConfigurationWriter.WorkflowAddress,
    chords: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord],
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    let original = try wildcardBinding(at: address, layout: layout)
    guard chords.count == original.prefix.count else { throw ConfigurationWriter.SaveError.invalidKeyboardSequence }

    var binding = original.binding
    try binding.replacePrefix(original.prefix, with: chords, layout: layout)
    guard binding != original.binding else { return }

    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard let proposed = compiler.sequence(for: binding.savedShortcuts), proposed.endsWithAnyKey,
          ([proposed.signature] + proposed.continuation).map(\.keyCode) == chords.map(\.keyCode),
          !chords[0].modifiers.isEmpty || original.prefix[0].modifiers.isEmpty else {
      throw ConfigurationWriter.SaveError.invalidKeyboardSequence
    }

    // Exercise dormant rules without changing saved group or workflow enablement.
    var before = self
    before.configurations[0].groups[original.groupIndex].isEnabled = true
    try before.editWorkflow(at: address) { $0.isEnabled = true }
    var after = before
    try after.editWorkflow(at: address) { $0.keyboardBinding = binding }
    let old = original.isActive ? original.signatures : []
    let protected = old + [proposed.signature] + proposed.continuation
    try before.checkWildcardNeighbors(address, signatures: protected, compiler: compiler, scope: original.scope)
    try before.checkWildcardExecutionBoundaries(in: after)
    try before.verifyClaimPeers(in: after, excluding: [], layout: layout)
    try before.checkWildcardSharedRules(in: after, layout: layout)

    try editWorkflow(at: address) { $0.keyboardBinding = binding }
    requiresActivationReview = true
  }
}

private extension ConfigurationFile {
  struct WildcardBinding {
    let binding: KeyboardTriggers.Binding
    let prefix: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord]
    let signatures: [KeyboardTriggers.Signature]
    let groupIndex: Int
    let scope: GroupApplicationRule
    let isActive: Bool
  }

  func wildcardBinding(
    at address: ConfigurationWriter.WorkflowAddress, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> WildcardBinding {
    let row = try workflow(at: address)
    guard schemaVersion == Self.nativeVersion, configurations.count == 1, configurations[0].legacyFields == nil,
          !row.id.isEmpty, workflowIDCounts[row.id] == 1, row.hasUnreviewedWildcardBinding,
          let binding = row.keyboardBinding,
          !configurations[0].groups.contains(where: { $0.shortcutReservations?.contains { $0.id == row.id } == true })
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    let (_, groupIndex) = try groupIndices(address.groupID, in: address.configurationID)
    let group = configurations[0].groups[groupIndex]
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard group.legacyFields == nil, let scope = group.applicationRule, scope.isValid,
          let sequence = compiler.sequence(for: binding.savedShortcuts), sequence.endsWithAnyKey else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
    }

    let signatures = [sequence.signature] + sequence.continuation
    guard let prefix = ConfigurationDocument.Workflow.bindingChords(
      codes: signatures.map(\.keyCode), shortcuts: binding.shortcuts.dropLast(),
    ) else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    return .init(
      binding: binding, prefix: prefix, signatures: signatures, groupIndex: groupIndex, scope: scope,
      isActive: group.isEnabled && row.isEnabled,
    )
  }

  func checkWildcardNeighbors(
    _ address: ConfigurationWriter.WorkflowAddress, signatures: [KeyboardTriggers.Signature],
    compiler: KeyboardTriggers.Compiler, scope: GroupApplicationRule,
  ) throws {
    let protected = Set(signatures.flatMap(\.wildcardAliases))
    // shortcut: Reject overlapping fixed chords conservatively until wildcard precedence can be validated per branch.
    for group in configurations[0].groups where scope.wildcardIntersects(group.applicationRule ?? .all) {
      for peer in group.keyboardClaimRows where peer.id != address.workflowID {
        let archived = try peer.resolvedKeyboardBinding()?.savedShortcuts.compactMap(compiler.signature) ?? []
        let generated = group.generatedModifiers(for: peer) ?? []
        let variants = archived.flatMap { signature in
          generated.map {
            KeyboardTriggers.Signature(keyCode: signature.keyCode, flags: signature.flags | $0.flags.rawValue)
          }
        }
        let known = archived + variants + peer.wildcardPeerChords
        guard protected.isDisjoint(with: known.flatMap(\.wildcardAliases)) else {
          throw ConfigurationWriter.SaveError.keyboardShortcutConflict
        }
      }
    }
  }

  func checkWildcardSharedRules(in candidate: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
    for requireMarker in [false, true] {
      var before: [KeyboardTriggers.Rule] = []
      var after: [KeyboardTriggers.Rule] = []
      _ = legacyKeyboardRoutes(layout: layout, requireMarker: requireMarker) { before.append($0) }
      _ = candidate.legacyKeyboardRoutes(layout: layout, requireMarker: requireMarker) { after.append($0) }
      guard before.elementsEqual(after, by: { $0.hasSameWildcardPeerBehavior(as: $1) }) else {
        throw ConfigurationWriter.SaveError.keyboardShortcutConflict
      }
    }
  }

  func checkWildcardExecutionBoundaries(in candidate: Self) throws {
    let before = withoutManualInvocationReviews().activationReview()
    let after = candidate.withoutManualInvocationReviews().activationReview()
    guard before.runnableWorkflows.map(\.id) == after.runnableWorkflows.map(\.id),
          before.triggerOnlyWorkflows.map(\.id) == after.triggerOnlyWorkflows.map(\.id),
          before.keyboardOnlyWorkflows.map(\.id) == after.keyboardOnlyWorkflows.map(\.id),
          before.workflowsRequiringInlineShellApproval.map(\.id) ==
          after.workflowsRequiringInlineShellApproval.map(\.id),
          keyboardCandidates().map(\.routeID) == candidate.keyboardCandidates().map(\.routeID) else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }
  }
}

private extension ConfigurationDocument.Workflow {
  var hasUnreviewedWildcardBinding: Bool {
    guard let binding = keyboardBinding, binding.shortcuts.last?.key == "any",
          KeyboardSequenceActivation.supportedLengths.contains(binding.shortcuts.count) else { return false }

    return !hasExplicitActivation && trigger == nil && keyboardShortcuts == nil && legacyFields == nil &&
      metadata == nil && reviewedOriginalKeyCode == nil && reviewedLayoutConversion == nil &&
      reviewedQuoteLayerTap == nil && importedKeyboardRoute == nil && snippetBinding == nil &&
      applicationBindings == nil && (binding.holdDuration.map { $0.isFinite && $0 >= 0 } ?? true)
  }

  var wildcardPeerChords: [KeyboardTriggers.Signature] {
    let singles = [keyboardActivation, keyboardModeActivation].compactMap(\.self).map {
      KeyboardTriggers.Signature(keyCode: $0.keyCode, workflowModifiers: $0.modifiers)
    }
    let sequence = (keyboardSequenceActivation?.chords ?? []).map {
      KeyboardTriggers.Signature(keyCode: $0.keyCode, workflowModifiers: $0.modifiers)
    }
    return singles + sequence + (importedKeyboardRoute?.keys.map(\.signature) ?? [])
  }
}

private extension ConfigurationFile.GroupApplicationRule {
  func wildcardIntersects(_ other: Self) -> Bool {
    if case let .allow(ids) = self { return ids.contains(where: other.permits) }
    if case let .allow(ids) = other { return ids.contains(where: permits) }
    return true
  }
}

private extension KeyboardTriggers.Signature {
  var wildcardAliases: [Self] {
    ([self] + functionKeyFallbacks).map(\.workflowSignature)
  }
}

private extension KeyboardTriggers.Rule {
  func hasSameWildcardPeerBehavior(as other: Self) -> Bool {
    workflowID == other.workflowID && signature == other.signature && continuation == other.continuation &&
      endsWithAnyKey == other.endsWithAnyKey && passthrough == other.passthrough && allowRepeat == other.allowRepeat &&
      holdDuration == other.holdDuration && keepLastPartialMatch == other.keepLastPartialMatch &&
      releaseAfter == other.releaseAfter && leaderKey == other.leaderKey &&
      allowedBundleIdentifiers == other.allowedBundleIdentifiers &&
      disallowedBundleIdentifiers == other.disallowedBundleIdentifiers && modeIDs == other.modeIDs &&
      isGroupEnabled == other.isGroupEnabled && isWorkflowEnabled == other.isWorkflowEnabled &&
      isAvailable == other.isAvailable && requiresOwnedPrefix == other.requiresOwnedPrefix &&
      retainWhileModifierHeld == other.retainWhileModifierHeld
  }
}
