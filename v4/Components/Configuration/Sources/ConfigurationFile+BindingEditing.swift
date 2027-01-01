import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension KeyboardTriggers.Modifier {
  var family: ConfigurationDocument.Workflow.KeyboardActivation.Modifier? {
    switch self {
    case .leftCommand, .rightCommand: .command
    case .leftControl, .rightControl: .control
    case .leftOption, .rightOption: .option
    case .leftShift, .rightShift: .shift
    case .function: .function
    case .capsLock: nil
    }
  }
}

public extension ConfigurationDocument.Workflow {
  var editableBindingChords: [KeyboardSequenceActivation.Chord]? {
    guard let route = importedKeyboardRoute else { return nil }

    return bindingChords(codes: route.keys.map(\.code))
  }

  func bindingChords(layout: KeyCodeSystem.Layout.ShortcutLookup) -> [KeyboardSequenceActivation.Chord]? {
    guard let binding = keyboardBinding,
          let path = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode).signatures(for: binding.savedShortcuts),
          importedKeyboardRoute == nil || importedKeyboardRoute?.keys.map(\.signature) == path else { return nil }

    return bindingChords(codes: path.map(\.keyCode))
  }

  private func bindingChords(codes: [UInt16]) -> [KeyboardSequenceActivation.Chord]? {
    guard let binding = keyboardBinding,
          trigger == nil, keyboardShortcuts == nil, keyboardActivation == nil, keyboardModeActivation == nil,
          keyboardSequenceActivation == nil, reviewedOriginalKeyCode == nil, reviewedLayoutConversion == nil,
          reviewedQuoteLayerTap == nil, codes.count == binding.shortcuts.count,
          (1 ... KeyboardSequenceActivation.supportedLengths.upperBound).contains(codes.count) else { return nil }

    return Self.bindingChords(codes: codes, shortcuts: binding.shortcuts)
  }

  internal static func bindingChords(
    codes: [UInt16], shortcuts: some Collection<KeyboardTriggers.Binding.Chord>,
  ) -> [KeyboardSequenceActivation.Chord]? {
    var result = [KeyboardSequenceActivation.Chord]()
    for (code, shortcut) in zip(codes, shortcuts) {
      let sides = shortcut.modifiers ?? []
      let modifiers = sides.compactMap(\.family)
      guard code < 128, shortcut.key != "any", modifiers.count == sides.count,
            Set(modifiers).count == modifiers.count else { return nil }

      result.append(.init(keyCode: code, modifiers: modifiers))
    }
    return result
  }
}

public extension ConfigurationFile {
  /// Only a previously reviewed route may retain a marker. A proposal stays a proposal.
  mutating func setBindingChords(
    at address: ConfigurationWriter.WorkflowAddress,
    chords: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord],
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    let row = try workflow(at: address)
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard schemaVersion == Self.nativeVersion, workflowIDCounts[row.id] == 1,
          var binding = row.keyboardBinding, let original = row.bindingChords(layout: layout),
          original.count == chords.count
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    try binding.replacePrefix(original, with: chords, layout: layout)
    guard binding != row.keyboardBinding else { return }
    guard let path = compiler.signatures(for: binding.savedShortcuts), path.map(\.keyCode) == chords.map(\.keyCode),
          !chords[0].modifiers.isEmpty || original[0].modifiers.isEmpty else {
      throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
    }

    // Match dormant claims in an enabled copy. Never save the preview's enablement.
    let (c, g) = try groupIndices(address.groupID, in: address.configurationID)
    var preview = self
    preview.configurations[c].groups[g].isEnabled = true
    try preview.editWorkflow(at: address) { $0.isEnabled = true }
    let proposal = try preview.validateBinding(binding, path: path, at: address, layout: layout)
    try editWorkflow(at: address) {
      $0.keyboardBinding = binding
      if $0.importedKeyboardRoute != nil { $0.importedKeyboardRoute = proposal }
    }
    requiresActivationReview = true
  }

  private func validateBinding(
    _ binding: KeyboardTriggers.Binding, path: [KeyboardTriggers.Signature],
    at address: ConfigurationWriter.WorkflowAddress, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> ImportedKeyboardRoute {
    let row = try workflow(at: address)
    var edited = self
    try edited.editWorkflow(at: address) {
      $0.keyboardBinding = binding
      $0.importedKeyboardRoute = nil
    }
    var rules = [KeyboardTriggers.Rule]()
    var proposal = edited.legacyKeyboardRoutes(layout: layout, requireMarker: false) { rules.append($0) }[row.id]
    let script = proposal == nil && row.importedKeyboardRoute == nil
    if script {
      edited.requiresActivationReview = false
      proposal = edited.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)[row.id]
    }
    guard let proposal, proposal.keys.map(\.signature) == path else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    if row.importedKeyboardRoute != nil {
      try edited.editWorkflow(at: address) { $0.importedKeyboardRoute = proposal }
    } else if !script {
      try Self.validateSharedPath(proposal, id: row.id, family: rules.filter { $0.signature == path.first })
    }
    try verifyClaimPeers(in: edited, excluding: [], layout: layout, rekeying: row)
    return proposal
  }

  mutating func clearBinding(
    at address: ConfigurationWriter.WorkflowAddress, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    let row = try workflow(at: address)
    let held = row.keyboardSequenceActivation?.heldLeader == true
    guard schemaVersion == Self.nativeVersion, configurations.count == 1,
          workflowIDCounts[row.id] == 1, row.keyboardBinding != nil,
          row.trigger == nil, row.keyboardShortcuts == nil, row.keyboardModeActivation == nil,
          row.keyboardActivation == nil, row.reviewedOriginalKeyCode == nil, row.reviewedLayoutConversion == nil,
          row.applicationActivationBundleID == nil, row.applicationCompanionActivation == nil,
          held ? row.importedKeyboardRoute == nil :
          row.keyboardSequenceActivation == nil && row.reviewedQuoteLayerTap == nil
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    var edited = self
    try edited.editWorkflow(at: address) {
      $0.keyboardBinding = nil
      $0.importedKeyboardRoute = nil
      $0.keyboardSequenceActivation = nil
      $0.reviewedQuoteLayerTap = nil
      if !row.hasOnlyRepeatableCommands, $0.hasOnlyRepeatableCommands { $0.preventsReplay = true }
    }
    edited.requiresActivationReview = true
    let before = withoutManualInvocationReviews().activationReview()
    let after = edited.withoutManualInvocationReviews().activationReview()
    let heldPeers = originalHeldRoutes(0, layout: layout).filter { $0.key != row.id }
    guard before.runnableWorkflows.map(\.id) == after.runnableWorkflows.map(\.id),
          before.triggerOnlyWorkflows.map(\.id) == after.triggerOnlyWorkflows.map(\.id),
          before.keyboardOnlyWorkflows.map(\.id) == after.keyboardOnlyWorkflows.map(\.id),
          before.workflowsRequiringInlineShellApproval.map(\.id) ==
          after.workflowsRequiringInlineShellApproval.map(\.id),
          keyboardCandidates().map(\.routeID) == edited.keyboardCandidates().map(\.routeID),
          heldPeers == edited.originalHeldRoutes(0, layout: layout)
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    try verifyClaimPeers(in: edited, excluding: [row.id], layout: layout, heldEdit: held ? row.id : nil)
    self = edited
  }
}

extension ConfigurationFile {
  func validateScriptLeaf(
    _ id: String, from old: ImportedKeyboardRoute, to route: ImportedKeyboardRoute,
    rules: [KeyboardTriggers.Rule], layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    guard old.keys.dropLast() == route.keys.dropLast(), old.keys.last?.flags == route.keys.last?.flags,
          old.keys.last?.code != route.keys.last?.code else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    // A later winner must not steal an unapproved leaf or expose a shadowed one.
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    let previous = old.keys.map(\.signature)
    let proposed = route.keys.map(\.signature)
    for group in configurations.flatMap(\.groups) where group.isEnabled {
      for peer in group.keyboardClaimRows where peer.isEnabled && peer.id != id {
        guard let binding = try peer.resolvedKeyboardBinding(),
              let path = compiler.sequence(for: binding.savedShortcuts) else { continue }

        let keys = [path.signature] + path.continuation
        if keys == previous || keys == proposed || (path.endsWithAnyKey && previous.dropLast().elementsEqual(keys)) {
          throw ConfigurationWriter.SaveError.keyboardShortcutConflict
        }
      }
    }
    guard route.claimsSharedPrefix == true else { return }

    var family = rules.filter { $0.signature == proposed.first }
    let indices = family.indices.filter { family[$0].workflowID == id }
    guard indices.count == 1, let index = indices.first, !family[index].isAvailable else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    if route.isolatedShellContinuations != nil {
      family.append(contentsOf: route.isolatedShellRules(for: family[index]))
    } else {
      family[index] = route.sharedShellRule(family[index], requiresOwner: true)
    }
    try Self.validateSharedPath(route, id: id, family: family)
  }

  func synchronizeHeldPath(
    at address: ConfigurationWriter.WorkflowAddress, row: ConfigurationDocument.Workflow,
    candidate: inout Self, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    guard schemaVersion == Self.nativeVersion, configurations.count == 1,
          var binding = row.keyboardBinding, binding.shortcuts.count == 2,
          let original = row.keyboardSequenceActivation, original.chords.allSatisfy(\.modifiers.isEmpty),
          let sequence = try candidate.workflow(at: address).keyboardSequenceActivation,
          sequence.chords.allSatisfy(\.modifiers.isEmpty)
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

    var expected = originalHeldRoutes(0, layout: layout)
    guard let previous = expected[row.id],
          previous.keys.map(\.code) == original.chords.map(\.keyCode),
          row.reviewedQuoteLayerTap == nil || row.reviewedQuoteLayerTap == previous
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

    for i in sequence.chords.indices where original.chords[i].keyCode != sequence.chords[i].keyCode {
      let code = Int(sequence.chords[i].keyCode)
      guard let label = KeyCodeSystem.specialKeys[code] ?? layout.printableLabel(at: code) else {
        throw ConfigurationWriter.SaveError.invalidKeyboardSequence
      }

      binding.shortcuts[i].key = label
    }
    try candidate.editWorkflow(at: address) {
      $0.keyboardBinding = binding
      // An old tap review is not consent for a different physical path.
      $0.reviewedQuoteLayerTap = nil
    }
    let proposed = candidate.originalHeldRoutes(0, layout: layout)
    guard let next = proposed[row.id], next.keys.map(\.code) == sequence.chords.map(\.keyCode)
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    expected[row.id]?.keys = next.keys
    guard proposed == expected else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    try verifyClaimPeers(in: candidate, excluding: [], layout: layout, heldEdit: row.id)
  }
}

extension KeyboardTriggers.Binding {
  mutating func replacePrefix(
    _ original: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord],
    with chords: [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord],
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    for i in chords.indices {
      let chord = chords[i]
      guard chord.keyCode < 128, Set(chord.modifiers).count == chord.modifiers.count else {
        throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
      }

      if chord.keyCode != original[i].keyCode {
        let code = Int(chord.keyCode)
        guard let label = KeyCodeSystem.specialKeys[code] ?? layout.printableLabel(at: code) else {
          throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
        }

        shortcuts[i].key = label
      }
      if Set(chord.modifiers) != Set(original[i].modifiers) {
        shortcuts[i].modifiers = shortcuts[i].sides(for: chord.modifiers)
      }
    }
  }
}

extension KeyboardTriggers.Binding.Chord {
  func sides(
    for selected: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) -> [KeyboardTriggers.Modifier]? {
    guard !selected.isEmpty else { return nil }

    let saved = modifiers ?? []
    return selected.map { modifier in
      if let side = saved.first(where: { $0.family == modifier }) { return side }
      switch modifier {
      case .command: return .leftCommand
      case .control: return .leftControl
      case .option: return .leftOption
      case .shift: return .leftShift
      case .function: return .function
      }
    }
  }
}
