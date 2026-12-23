import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

extension ConfigurationDocument.Group {
  struct ShortcutReservation: Codable, Sendable {
    let id: String
    let position: Int
    let isEnabled: Bool
    // Earlier pending schema-2 exports stored only trigger.
    let trigger: LegacyJSON?
    let keyboardBinding: KeyboardTriggers.Binding?
    /// Nil means no generated claims. An empty list still reserves the root and terminal.
    let generatedModifiers: [KeyboardTriggers.Modifier]?
  }

  /// Only the claim readers see these placeholders. They never enter the document's workflow list.
  var keyboardClaimRows: [ConfigurationDocument.Workflow] {
    guard let shortcutReservations else { return workflows }

    var rows = workflows
    for claim in shortcutReservations {
      let row = ConfigurationDocument.Workflow(
        id: claim.id, name: "Reserved shortcut", isEnabled: claim.isEnabled, commands: [], trigger: claim.trigger,
        keyboardBinding: claim.keyboardBinding,
      )
      rows.insert(row, at: min(max(0, claim.position), rows.count))
    }
    return rows
  }

  func generatedModifiers(for row: ConfigurationDocument.Workflow) -> [KeyboardTriggers.Modifier]? {
    if let claim = shortcutReservations?.first(where: { $0.id == row.id }) { return claim.generatedModifiers }
    return row.workspaceToggleModifiers
  }

  mutating func reserveShortcuts(withholding ids: Set<String>) throws {
    guard shortcutReservations == nil else { throw ConfigurationWriter.SaveError.unsupportedSource }

    for index in workflows.indices where workflows[index].trigger != nil {
      if let binding = try workflows[index].resolvedKeyboardBinding() {
        workflows[index].keyboardBinding = binding
        workflows[index].trigger = nil
      } else if !ids.contains(workflows[index].id) {
        try workflows[index].convertNonKeyboardTrigger()
      }
    }

    var claims = [ShortcutReservation]()
    var skipped = 0
    for (position, row) in workflows.enumerated() where ids.contains(row.id) {
      guard row.keyboardActivation == nil, row.keyboardModeActivation == nil, row.keyboardSequenceActivation == nil,
            row.keyboardShortcuts == nil, row.reviewedOriginalKeyCode == nil, row.reviewedLayoutConversion == nil,
            row.reviewedQuoteLayerTap == nil, row.applicationActivationBundleID == nil,
            row.applicationCompanionActivation == nil, row.trigger == nil,
            row.snippetBinding == nil, row.applicationBindings == nil
      else { throw ConfigurationWriter.SaveError.unsupportedSource }
      guard let binding = row.keyboardBinding else {
        guard row.importedKeyboardRoute == nil else { throw ConfigurationWriter.SaveError.unsupportedSource }

        skipped += 1
        continue
      }

      claims.append(.init(
        id: row.id, position: position - skipped, isEnabled: row.isEnabled, trigger: nil, keyboardBinding: binding,
        generatedModifiers: generatedModifiers(for: row),
      ))
    }
    if !claims.isEmpty { shortcutReservations = claims }
    workflows.removeAll { ids.contains($0.id) }
  }
}

private extension KeyboardTriggers.Binding {
  func overlaps(
    _ root: ConfigurationFile.WorkflowRoot, compiler: KeyboardTriggers.Compiler,
    generatedModifiers: [KeyboardTriggers.Modifier]?,
  ) -> Bool {
    let path = savedShortcuts.compactMap(compiler.signature)
    guard let first = path.first?.workflowSignature else { return false }

    if root.matches(first) || first.functionKeyFallbacks.contains(root.signature) { return true }
    guard let generatedModifiers else { return false }

    if shortcuts.count > 1 {
      return first.keyCode == root.signature.keyCode || path.last?.keyCode == root.signature.keyCode
    }
    return generatedModifiers.contains {
      let generated = KeyboardTriggers.Signature(keyCode: first.keyCode, flags: first.flags | $0.flags.rawValue)
      return root.matches(generated.workflowSignature)
    }
  }
}

extension ConfigurationFile {
  // Authored chords use family flags, so a sided reservation also blocks its unsided equivalent.
  func checkReservedRoot(_ root: WorkflowRoot, layout: KeyCodeSystem.Layout.ShortcutLookup?) throws {
    guard schemaVersion == Self.nativeVersion else { return }

    let compiler = layout.map { KeyboardTriggers.Compiler(lookup: $0.triggerKeyCode) }
    for group in configurations.flatMap(\.groups) where group.isEnabled {
      if let bundle = root.bundle, group.applicationRule?.permits(bundle) == false { continue }
      for row in group.keyboardClaimRows where row.isEnabled && row.importedKeyboardRoute == nil &&
        row.keyboardSequenceActivation == nil {
        guard row.keyboardBinding != nil || group.shortcutReservations?.contains(where: { $0.id == row.id }) == true
        else { continue }
        guard let binding = try row.resolvedKeyboardBinding()
        else { throw ConfigurationWriter.SaveError.unsupportedSource }
        guard let compiler else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

        if binding.overlaps(root, compiler: compiler, generatedModifiers: group.generatedModifiers(for: row)) {
          throw ConfigurationWriter.SaveError.keyboardShortcutConflict
        }
      }
    }
  }

  var hasValidTriggerBindings: Bool {
    let native = schemaVersion == Self.nativeVersion
    for configuration in configurations {
      if let modes = configuration.modeDefinitions {
        guard native, configuration.userModes == nil, UserModeDefinition.valid(modes) else { return false }
      }
    }
    for group in configurations.flatMap(\.groups) {
      if let scope = group.applicationScope {
        guard native, group.rule == nil, scope.rule?.isValid == true else { return false }
      }
      if let modes = group.modeMemberships {
        guard native, group.userModes == nil, UserModeDefinition.valid(modes) else { return false }
      }
      if let claims = group.shortcutReservations {
        guard native, claims.allSatisfy({
          if let binding = $0.keyboardBinding { return $0.trigger == nil && binding.isValidClaim }
          return $0.trigger != nil
        }) else { return false }
      }
      for row in group.workflows {
        if let bindings = row.applicationBindings {
          guard native, row.trigger == nil, row.keyboardBinding == nil, row.snippetBinding == nil,
                !bindings.isEmpty, Set(bindings.map(\.id)).count == bindings.count,
                bindings.allSatisfy({ !$0.id.isEmpty && Set($0.contexts).count == $0.contexts.count })
          else { return false }
        } else if let snippet = row.snippetBinding {
          guard native, row.trigger == nil, row.keyboardBinding == nil, !snippet.id.isEmpty,
                !snippet.text.isEmpty else { return false }
        } else if let binding = row.keyboardBinding {
          guard native, row.trigger == nil, binding.isValidClaim else { return false }
        }
      }
    }
    return true
  }

  /// Offline migration projection only. Publication still requires durable recovery.
  func withholdingIncompleteWorkflows(layout: KeyCodeSystem.Layout.ShortcutLookup) throws -> Self {
    let ids = incompleteMigrationWorkflowIDs
    if schemaVersion == Self.nativeVersion, ids.isEmpty { return self }

    let counts = workflowIDCounts
    guard ids.allSatisfy({ !$0.isEmpty && counts[$0] == 1 }) else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    var copy = self
    copy.schemaVersion = Self.nativeVersion
    copy.requiresActivationReview = true
    for c in copy.configurations.indices {
      if let modes = UserModeDefinition.exact(copy.configurations[c].userModes) {
        copy.configurations[c].modeDefinitions = modes
        copy.configurations[c].userModes = nil
      }
      for g in copy.configurations[c].groups.indices {
        copy.configurations[c].groups[g].convertApplicationScope()
        if let modes = UserModeDefinition.exact(copy.configurations[c].groups[g].userModes) {
          copy.configurations[c].groups[g].modeMemberships = modes
          copy.configurations[c].groups[g].userModes = nil
        }
        try copy.configurations[c].groups[g].reserveShortcuts(withholding: ids)
      }
    }
    try verifyClaimPeers(in: copy, excluding: ids, layout: layout)
    return copy
  }

  func verifyClaimPeers(
    in candidate: Self, excluding ids: Set<String>, layout: KeyCodeSystem.Layout.ShortcutLookup,
    rekeying row: ConfigurationDocument.Workflow? = nil, heldEdit: String? = nil,
  ) throws {
    // Compare post-review eligibility without clearing review in the returned document.
    var before = self
    var after = candidate
    before.requiresActivationReview = false
    after.requiresActivationReview = false
    let owners = before.approvedImportedKeyboardRoutes(layout: layout)
    var rules = [KeyboardTriggers.Rule]()
    let kept = after.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    var expected = owners.filter { !ids.contains($0.key) }
    if let id = row?.id, row?.importedKeyboardRoute != nil {
      guard let route = kept[id], expected[id] != nil,
            before.keyboardCandidates().map(\.routeID) == after.keyboardCandidates().map(\.routeID)
      else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

      try Self.validateSharedPath(route, id: id, family: rules.filter { $0.signature == route.keys.first?.signature })
      expected[id]?.keys = route.keys
    }
    let old = before.inactiveModeFallbacks(layout: layout, approved: owners).filter { !ids.contains($0.key) }
    let new = after.inactiveModeFallbacks(layout: layout, approved: kept)
    guard kept == expected,
          Self.sameKeyboardSequenceCoverage(
            before.keyboardSequenceActivations().filter { $0.workflowID != heldEdit },
            after.keyboardSequenceActivations().filter { $0.workflowID != heldEdit || ids.contains($0.workflowID) },
          ),
          old.count == new.count, old.allSatisfy({
            new[$0.key]?.route == $0.value.route && new[$0.key]?.mode == $0.value.mode
          }) else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    for (shell, held) in [(false, false), (true, false), (false, true)] {
      func proposals(_ file: Self) -> [String: ImportedKeyboardRoute] {
        file.legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: held, shellOnly: shell)
      }
      var prior = proposals(before).filter { !ids.contains($0.key) }
      let next = proposals(after)
      if let id = row?.id, !held, let route = next[id] {
        if shell, route.keys.count > 1 {
          guard let old = prior[id] else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

          try after.validateScriptLeaf(id, from: old, to: route, rules: rules, layout: layout)
        } else if shell {
          guard let old = prior[id], old.keys.count == 1,
                old.claimsSharedPrefix != true, route.claimsSharedPrefix != true,
                !prior.contains(where: { $0.key != id && $0.value.keys.first?.signature == old.keys.first?.signature }),
                !next.contains(where: { $0.key != id && $0.value.keys.first?.signature == route.keys.first?.signature })
          else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }
        }
        prior[id]?.keys = route.keys
      }
      guard next == prior else {
        throw ConfigurationWriter.SaveError.keyboardShortcutConflict
      }
    }
  }
}

extension ConfigurationDocument.Workflow {
  fileprivate mutating func convertNonKeyboardTrigger() throws {
    guard let trigger else { return }

    let bytes = Data(trigger.source.utf8)
    if let snippet = try V3SnippetTrigger.convert(bytes) {
      snippetBinding = .init(id: snippet.id, text: snippet.text)
    } else if let entries: [ApplicationBinding] = try? V3ApplicationTrigger.bindings(from: bytes) {
      applicationBindings = entries
    } else { return }
    self.trigger = nil
  }

  func resolvedKeyboardBinding() throws -> KeyboardTriggers.Binding? {
    guard let trigger else { return keyboardBinding }

    let bytes = Data(trigger.source.utf8)
    guard keyboardBinding == nil, ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes)
    else { throw ConfigurationWriter.SaveError.unsupportedSource }

    return try V3KeyboardBinding.convert(bytes)
  }
}

private extension KeyboardTriggers.Binding {
  var isValidClaim: Bool { !shortcuts.isEmpty && shortcuts.allSatisfy { !$0.key.isEmpty } }
}
