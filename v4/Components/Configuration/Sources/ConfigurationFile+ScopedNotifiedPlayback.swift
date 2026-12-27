import Foundation
import KeyCodeSystem

extension ConfigurationFile {
  /// Retain the existing proposal; only the normal shortcut review can supply a marker.
  mutating func migrateScopedNotifiedPlayback(previous: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
    guard !previous.requiresActivationReview, configurations.count == 1 else { return }

    lazy var original = previous.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    lazy var baseline = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    var candidate = self
    var changed = false
    for (g, group) in configurations[0].groups.enumerated() {
      guard group.isEnabled, group.hasApplicationScope, !group.hasUserModes else { continue }

      let scope = group.originalKeyboardScope
      guard scope.supported else { continue }

      for (w, workflow) in group.workflows.enumerated() {
        guard workflow.isEnabled, !workflow.hasExplicitActivation, workflow.reviewedLayoutConversion == nil,
              workflow.commands.count == 1, let row = workflow.commands.first, case .unsupported = row.content,
              let route = original[workflow.id], route.isScopedNotifiedPlayback, baseline[workflow.id] == route,
              Set(route.allowedBundles) == Set(scope.claims.compactMap(\.self)),
              previous.workflowCallers(of: workflow.id).isEmpty, let sequence = route.generatedKeyboardSequence,
              let native = row.migratedOpaqueKeyboardSequence(matching: { $0.reviewedPlayback == sequence })
        else { continue }

        candidate.configurations[0].groups[g].workflows[w].commands[0] = native
        candidate.configurations[0].groups[g].workflows[w].preventsManualExecution = true
        changed = true
      }
    }
    guard changed else { return }

    try verifyClaimPeers(in: candidate, excluding: [], layout: layout)
    candidate.requiresActivationReview = true
    self = candidate
  }
}
