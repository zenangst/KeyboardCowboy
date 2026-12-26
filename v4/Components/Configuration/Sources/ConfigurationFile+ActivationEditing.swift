import Commands
import Foundation
import KeyCodeSystem

extension ConfigurationFile {
  // Validate conflicts as if the group were enabled, but never save the preview's enablement.
  private func shortcutPreview(at address: ConfigurationWriter.WorkflowAddress) throws -> Self {
    let (c, g) = try groupIndices(address.groupID, in: address.configurationID)
    guard !configurations[c].groups[g].isEnabled, try isNativeKeyboardTarget(workflow(at: address)) else {
      return self
    }

    var preview = self
    preview.configurations[c].groups[g].isEnabled = true
    return preview
  }

  private var unscopedWorkflowsWithModes: [ConfigurationDocument.Workflow] {
    configurations.filter { $0.hasUserModes && $0.legacyFields == nil }
      .flatMap(\.groups)
      .filter { $0.isEnabled && !$0.hasApplicationScope && !$0.hasUserModes && $0.legacyFields == nil }
      .flatMap(\.workflows)
      .filter { $0.isEnabled && !$0.id.isEmpty }
  }

  // A mode catalog does not put a newly authored workflow in a mode.
  private func isNativeKeyboardTarget(_ row: ConfigurationDocument.Workflow) -> Bool {
    schemaVersion == Self.nativeVersion && !row.hasTrigger && row.keyboardShortcuts == nil &&
      row.legacyFields == nil && row.metadata == nil && row.keyboardModeActivation == nil &&
      row.importedKeyboardRoute == nil && row.reviewedOriginalKeyCode == nil &&
      row.reviewedQuoteLayerTap == nil && row.reviewedLayoutConversion == nil &&
      row.applicationActivationBundleID == nil && row.applicationCompanionActivation == nil
  }

  var nativeChordWorkflows: [ConfigurationDocument.Workflow] {
    explicitActivationWorkflows + unscopedWorkflowsWithModes.filter {
      isNativeKeyboardTarget($0) && $0.executionSupport.supportsKeyboardActivation
    }
  }

  var sequenceWorkflows: [ConfigurationDocument.Workflow] {
    explicitActivationWorkflows + unscopedWorkflowsWithModes.filter {
      isNativeKeyboardTarget($0) || ($0.keyboardSequenceActivation?.heldLeader == true && $0.supportsSequenceActivation)
    }
  }
}

public extension ConfigurationFile {
  /// Find unambiguous explicit chords in saved order. The caller must also enforce approval.
  func keyboardActivations(activeModeID: String? = nil) -> [KeyboardActivation] {
    resolveKeyboardActivations(keyboardCandidates(), activeModeID: activeModeID)
  }

  /// Check whether the Editor can offer its single-chord picker, including the v3 import pilot.
  func checkKeyboardShortcutEligibility(at address: ConfigurationWriter.WorkflowAddress) throws {
    _ = try shortcutPreview(at: address).keyboardShortcutTarget(at: address)
  }

  func checkKeyboardShortcutEligibility(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    if editableKeyboardShortcutChord(at: address, layout: layout) != nil { return }

    try checkKeyboardShortcutEligibility(at: address)
  }

  /// The physical chord of a separately reviewed shell route with no ordinary activation marker.
  func editableKeyboardShortcutChord(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord? {
    shellKeyboardShortcut(at: address, layout: layout)?.chord
  }

  private func keyboardShortcutTarget(
    at address: ConfigurationWriter.WorkflowAddress,
  ) throws -> (workflow: ConfigurationDocument.Workflow, isImported: Bool) {
    let workflow = try workflow(at: address)
    guard !workflow.id.isEmpty, workflowIDCounts[workflow.id] == 1, workflow.importedKeyboardRoute == nil else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
    }

    if importedKeyboardShortcutWorkflows.contains(where: { $0.id == workflow.id }) {
      return (workflow, true)
    }

    guard workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          workflow.keyboardActivation?.isImportedWorkflowShortcut != true, workflow.keyboardActivation?.modeID == nil,
          workflow.keyboardActivation?.bundleIdentifier.map(Self.isExactBundleID) ?? true,
          nativeChordWorkflows.contains(where: { $0.id == workflow.id }),
          workflow.supportsExplicitChord() || workflow.needsConsumingPeekShortcut
          || (workflow.keyboardActivation?.consumesInput == true && workflow.keyboardPeek != nil)
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    return (workflow, false)
  }

  func canClearKeyboardShortcut(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    guard let workflow = try? workflow(at: address), let chord = workflow.keyboardActivation else { return false }

    return chord.modeID == nil && workflow.keyboardModeActivation == nil && workflow.keyboardSequenceActivation == nil
  }

  func canClearKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> Bool {
    shellKeyboardShortcut(at: address, layout: layout) != nil || canClearKeyboardShortcut(at: address)
  }

  mutating func clearKeyboardShortcut(at address: ConfigurationWriter.WorkflowAddress) throws {
    guard canClearKeyboardShortcut(at: address) else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    try editWorkflow(at: address) { $0.keyboardActivation = nil }
    // Removing a claim may expose a previously shadowed or conflicting route.
    requiresActivationReview = true
  }

  mutating func clearKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    if shellKeyboardShortcut(at: address, layout: layout) != nil {
      try clearShellKeyboardShortcut(at: address, layout: layout)
    } else {
      try clearKeyboardShortcut(at: address)
    }
  }

  /// Save a picker-authored chord and require activation review when the chord changes.
  mutating func setKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress, keyCode: UInt16,
    modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
    layout: KeyCodeSystem.Layout.ShortcutLookup? = nil,
  ) throws {
    let conflicts = try applyKeyboardShortcut(at: address, keyCode: keyCode, modifiers: modifiers, layout: layout)
    guard conflicts.isEmpty else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }
  }

  /// Validate the same proposal as a save without changing the saved file.
  func keyboardShortcutConflicts(
    at address: ConfigurationWriter.WorkflowAddress, keyCode: UInt16,
    modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
    layout: KeyCodeSystem.Layout.ShortcutLookup? = nil,
  ) throws -> Set<String> {
    var preview = self
    return try preview.applyKeyboardShortcut(at: address, keyCode: keyCode, modifiers: modifiers, layout: layout)
  }

  private mutating func applyKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress, keyCode: UInt16,
    modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
    layout: KeyCodeSystem.Layout.ShortcutLookup?,
  ) throws -> Set<String> {
    let preview = try shortcutPreview(at: address)
    if let layout, let shortcut = preview.shellKeyboardShortcut(at: address, layout: layout) {
      try setShellKeyboardShortcut(shortcut, at: address, keyCode: keyCode, modifiers: modifiers, layout: layout)
      return []
    }
    let (workflow, isImported) = try preview.keyboardShortcutTarget(at: address)
    guard Self.isValidKeyboardChord(keyCode: keyCode, modifiers: modifiers) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
    }

    let original = workflow.keyboardActivation
    var chord = ConfigurationDocument.Workflow.KeyboardActivation(
      keyCode: keyCode, modifiers: modifiers, bundleIdentifier: original?.bundleIdentifier,
      consumesInput: workflow.needsConsumingPeekShortcut ? true : original?.consumesInput,
    )
    let root = WorkflowRoot(
      code: keyCode,
      modifiers: modifiers,
      bundle: chord.bundleIdentifier,
      acceptsFnAlias: !(chord.consumesInput == true && workflow
        .keyboardPeek != nil),
    )
    if preview.importedKeyboardRootIsReserved(root) {
      return Set(preview.configurations
        .flatMap(\.groups)
        .filter(\.isEnabled)
        .flatMap(\.workflows)
        .filter {
          $0.isEnabled && $0.importedKeyboardRoute.map(root.overlaps) == true
        }
        .map(\.id))
    }

    if isImported { chord.isImportedWorkflowShortcut = true }
    if original?.keyCode == keyCode, original.map({ Set($0.modifiers) }) == Set(modifiers) {
      return try preview.competingClaims(for: address.workflowID)
    }

    try preview.checkReservedRoot(root, layout: layout)
    var edited = preview
    try edited.editWorkflow(at: address) { $0.keyboardActivation = chord }
    let claims = try edited.competingClaims(for: address.workflowID)
    if !claims.isEmpty { return claims }
    let changed = preview.changedKeyboardRoutes(in: edited, editing: address.workflowID, from: original, to: chord)
    if !changed.isEmpty { return changed }

    try editWorkflow(at: address) { $0.keyboardActivation = chord }
    requiresActivationReview = true
    return []
  }

  private func competingClaims(for id: String) throws -> Set<String> {
    let candidates = keyboardCandidates()
    if resolveKeyboardActivations(candidates, activeModeID: nil).contains(where: { $0.workflowID == id }) { return [] }
    guard let target = candidates.first(where: { $0.workflowID == id }) else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    let claims = candidates.filter {
      $0.workflowID != id && $0.layer == target.layer && $0.chord.bundleIdentifier == target.chord.bundleIdentifier
    }
    guard !claims.isEmpty else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    return Set(claims.map(\.workflowID))
  }

  /// Includes declared modes with conflicting chords so selecting them still fails closed.
  var keyboardModeIDs: Set<String> { Set(keyboardCandidates().compactMap(\.chord.modeID)) }

  struct KeyboardMode: Identifiable, Sendable {
    public struct Binding: Identifiable, Sendable {
      public struct BindingID: Hashable, Sendable {
        let groupID: String
        let workflowID: String
        let occurrence: Int
      }

      public let id: BindingID
      public let workflowName: String
      public let groupName: String
      public let chord: ConfigurationDocument.Workflow.KeyboardActivation
      /// Nil when the saved binding cannot be installed. An empty set means no app exclusions.
      public let excludedBundleIdentifiers: Set<String>?
    }

    public let id: String
    public let bindings: [Binding]
  }

  /// Report saved mode bindings, including disabled or conflicting entries, without querying the Service.
  func configuredKeyboardModes(in configurationID: String) -> [KeyboardMode] {
    guard let configuration = configurations.first(where: { $0.id == configurationID }) else { return [] }

    var bindings: [String: [KeyboardMode.Binding]] = [:]
    var occurrences: [String: [String: Int]] = [:]
    let candidates = keyboardCandidates().filter { $0.chord.modeID != nil }
    let available = resolveKeyboardActivations(candidates, activeModeID: nil, preview: true)
    let routes = Dictionary(grouping: available, by: \.workflowID)
    for group in configuration.groups {
      for workflow in group.workflows {
        guard let chord = workflow.keyboardModeActivation, let modeID = chord.modeID, !modeID.isEmpty else { continue }

        let occurrence = occurrences[group.id, default: [:]][workflow.id, default: 0]
        occurrences[group.id, default: [:]][workflow.id] = occurrence + 1
        bindings[modeID, default: []].append(.init(
          id: .init(groupID: group.id, workflowID: workflow.id, occurrence: occurrence),
          workflowName: workflow.name, groupName: group.name, chord: chord,
          excludedBundleIdentifiers: routes[workflow.id]?.first?.excludedBundleIdentifiers,
        ))
      }
    }
    return bindings.keys.sorted().map { KeyboardMode(id: $0, bindings: bindings[$0, default: []]) }
  }

  func checkKeyboardSequenceEligibility(at address: ConfigurationWriter.WorkflowAddress) throws {
    try shortcutPreview(at: address).validateSequenceTarget(at: address)
  }

  private func validateSequenceTarget(at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard workflow.importedKeyboardRoute == nil, workflow.keyboardActivation == nil,
          workflow.keyboardModeActivation == nil,
          workflowIDCounts[workflow.id] == 1,
          workflow.supportsSequenceActivation,
          (explicitActivationWorkflows + unscopedWorkflowsWithModes).contains(where: { $0.id == workflow.id })
    else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence
    }
  }

  func canClearKeyboardSequence(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    guard let workflow = try? workflow(at: address) else { return false }

    return workflow.keyboardSequenceActivation != nil && workflow.keyboardActivation == nil && workflow
      .keyboardModeActivation == nil
  }

  mutating func clearKeyboardSequence(at address: ConfigurationWriter.WorkflowAddress) throws {
    guard canClearKeyboardSequence(at: address), try workflow(at: address).keyboardBinding == nil
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

    try editWorkflow(at: address) { $0.keyboardSequenceActivation = nil }
    requiresActivationReview = true
  }

  mutating func setKeyboardSequence(
    at address: ConfigurationWriter.WorkflowAddress,
    sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
    layout: KeyCodeSystem.Layout.ShortcutLookup? = nil,
  ) throws {
    let preview = try shortcutPreview(at: address)
    try preview.validateSequenceTarget(at: address)
    guard Self.isValidKeyboardSequence(sequence) else { throw ConfigurationWriter.SaveError.invalidKeyboardSequence }

    var edited = preview
    try edited.editWorkflow(at: address) { $0.keyboardSequenceActivation = sequence }
    let workflowID = address.workflowID
    guard edited.sequenceWorkflows.contains(where: { $0.id == workflowID }) else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence
    }

    let before = preview.keyboardSequenceActivations()
    let after = edited.keyboardSequenceActivations()
    guard let route = after.first(where: { $0.workflowID == workflowID }),
          Self.sameKeyboardSequenceCoverage(
            before.filter { $0.workflowID != workflowID },
            after.filter { $0.workflowID != workflowID },
          )
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    if let original = before.first(where: { $0.workflowID == workflowID }),
       original.signature == route.signature, original.sequence.bundleIdentifier == sequence.bundleIdentifier,
       original.sequence.consumesInput == sequence.consumesInput,
       (original.sequence.heldLeader == true) == (sequence.heldLeader == true),
       original.sequence.minimumHoldMilliseconds == sequence.minimumHoldMilliseconds,
       (original.sequence.allowRepeat == true) == (sequence.allowRepeat == true) { return }

    let row = try workflow(at: address)
    if row.keyboardBinding == nil, let first = sequence.chords.first {
      try preview.checkReservedRoot(.init(
        code: first.keyCode, modifiers: first.modifiers, bundle: sequence.bundleIdentifier, acceptsFnAlias: false,
      ), layout: layout)
    }
    if row.keyboardBinding != nil, let saved = row.keyboardSequenceActivation, saved.heldLeader == true {
      guard sequence.heldLeader == true, sequence.bundleIdentifier == saved.bundleIdentifier else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence
      }

      if saved.chords.map(\.keyCode) != sequence.chords.map(\.keyCode) ||
        saved.chords.map(\.modifiers) != sequence.chords.map(\.modifiers) {
        guard let layout else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

        try synchronizeHeldPath(at: address, row: row, candidate: &edited, layout: layout)
      }
    }
    try editWorkflow(at: address) { $0 = try edited.workflow(at: address) }
    requiresActivationReview = true
  }
}
