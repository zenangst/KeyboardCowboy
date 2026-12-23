import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationDocument.Group {
  struct ShortcutReservation: Codable, Sendable {
    let id: String
    let position: Int
    let isEnabled: Bool
    let trigger: LegacyJSON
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

    var claims = [ShortcutReservation]()
    var skipped = 0
    for (position, row) in workflows.enumerated() where ids.contains(row.id) {
      guard row.keyboardActivation == nil, row.keyboardModeActivation == nil, row.keyboardSequenceActivation == nil,
            row.keyboardShortcuts == nil, row.reviewedOriginalKeyCode == nil, row.reviewedLayoutConversion == nil,
            row.reviewedQuoteLayerTap == nil, row.applicationActivationBundleID == nil,
            row.applicationCompanionActivation == nil else { throw ConfigurationWriter.SaveError.unsupportedSource }
      guard let trigger = row.trigger else {
        guard row.importedKeyboardRoute == nil else { throw ConfigurationWriter.SaveError.unsupportedSource }

        skipped += 1
        continue
      }

      let bytes = Data(trigger.source.utf8)
      guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
            let fields = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
            fields.count == 1, let keys = try JSONDecoder().decode(SlotTrigger.self, from: bytes).keyboardShortcuts,
            !keys.shortcuts.isEmpty else {
        throw ConfigurationWriter.SaveError.unsupportedSource
      }

      claims.append(.init(
        id: row.id, position: position - skipped, isEnabled: row.isEnabled, trigger: trigger,
        generatedModifiers: generatedModifiers(for: row),
      ))
    }
    if !claims.isEmpty { shortcutReservations = claims }
    workflows.removeAll { ids.contains($0.id) }
  }
}

extension ConfigurationFile {
  /// Offline migration projection only. Publication still requires durable recovery.
  func withholdingIncompleteWorkflows(layout: KeyCodeSystem.Layout.ShortcutLookup) throws -> Self {
    let ids = incompleteMigrationWorkflowIDs
    guard !ids.isEmpty else { return self }

    let counts = workflowIDCounts
    guard ids.allSatisfy({ !$0.isEmpty && counts[$0] == 1 }) else {
      throw ConfigurationWriter.SaveError.unsupportedSource
    }

    var copy = self
    copy.schemaVersion = Self.nativeVersion
    copy.requiresActivationReview = true
    for c in copy.configurations.indices {
      for g in copy.configurations[c].groups.indices {
        try copy.configurations[c].groups[g].reserveShortcuts(withholding: ids)
      }
    }
    try verifyClaimPeers(in: copy, excluding: ids, layout: layout)
    return copy
  }

  func verifyClaimPeers(
    in candidate: Self, excluding ids: Set<String>, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    // Compare post-review eligibility without clearing review in the returned document.
    var before = self
    var after = candidate
    before.requiresActivationReview = false
    after.requiresActivationReview = false
    let owners = before.approvedImportedKeyboardRoutes(layout: layout)
    let kept = after.approvedImportedKeyboardRoutes(layout: layout)
    let old = before.inactiveModeFallbacks(layout: layout, approved: owners).filter { !ids.contains($0.key) }
    let new = after.inactiveModeFallbacks(layout: layout, approved: kept)
    guard kept == owners.filter({ !ids.contains($0.key) }),
          Self.sameKeyboardSequenceCoverage(before.keyboardSequenceActivations(), after.keyboardSequenceActivations()),
          old.count == new.count, old.allSatisfy({
            new[$0.key]?.route == $0.value.route && new[$0.key]?.mode == $0.value.mode
          }) else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    for (shell, held) in [(false, false), (true, false), (false, true)] {
      func proposals(_ file: Self) -> [String: ImportedKeyboardRoute] {
        file.legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: held, shellOnly: shell)
      }
      guard proposals(after) == proposals(before).filter({ !ids.contains($0.key) }) else {
        throw ConfigurationWriter.SaveError.keyboardShortcutConflict
      }
    }
  }
}
