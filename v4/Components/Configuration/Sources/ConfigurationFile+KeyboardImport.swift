import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationFile {
  mutating func importOriginalKeyboardTrigger(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws {
    let preview = try previewOriginalKeyboardTrigger(at: address, layout: layout)
    guard preview.newShellProposals.isEmpty else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    self = preview.file
  }

  struct ShellProposal: Equatable, Sendable {
    public let workflowID: String
    public let group: String
    public let name: String
    public let route: ImportedKeyboardRoute
  }

  /// Only the selected marker is staged. Additional proposals need disclosure, not execution grants.
  func previewOriginalKeyboardTrigger(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws -> (file: Self, newShellProposals: [ShellProposal]) {
    var copy = try stagingOriginalKeyboardTrigger(at: address, layout: layout)
    // Compare post-review eligibility, even when the document already has pending edits.
    var baseline = self
    baseline.requiresActivationReview = false
    copy.requiresActivationReview = false
    var shells = baseline.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    let after = copy.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    // A native review may retire its own automatic alternative, never another proposal.
    if !after.keys.contains(address.workflowID) { shells.removeValue(forKey: address.workflowID) }
    guard shells.allSatisfy({ after[$0.key] == $0.value })
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    copy.requiresActivationReview = true
    let selectedIsApplicationScript = try copy.workflow(at: address).importedKeyboardRoute?.applicationScript != nil
    let added = Self.additionalShellProposalIDs(
      after: Set(after.keys),
      baseline: Set(shells.keys),
      selectedID: address.workflowID,
      selectedIsApplicationScript: selectedIsApplicationScript,
    )
    guard !added.isEmpty else { return (copy, []) }

    return try (copy, copy.newShellProposals(added, in: after, for: address))
  }

  static func additionalShellProposalIDs(
    after: Set<String>,
    baseline: Set<String>,
    selectedID: String,
    selectedIsApplicationScript: Bool,
  ) -> Set<String> {
    after.subtracting(baseline).subtracting(selectedIsApplicationScript ? [selectedID] : [])
  }

  @inline(never) private func newShellProposals(
    _ added: Set<String>,
    in after: [String: ImportedKeyboardRoute],
    for address: ConfigurationWriter.WorkflowAddress,
  ) throws -> [ShellProposal] {
    guard !added.contains(address.workflowID), let selected = try workflow(at: address).importedKeyboardRoute,
          selected.claimsSharedPrefix == true else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    var proposals = [ShellProposal]()
    for group in configurations[0].groups {
      for peer in group.workflows where added.contains(peer.id) {
        guard let route = after[peer.id], route.claimsSharedPrefix == true,
              route.keys.first?.signature == selected.keys.first?.signature
        else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

        proposals.append(.init(workflowID: peer.id, group: group.name, name: peer.name, route: route))
      }
    }
    guard proposals.count == added.count else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    return proposals
  }

  /// Explicit alternative only. Never narrow a saved group or an existing review.
  func previewUnreservedTextOwner(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws -> Self {
    var copy = try stagingOriginalKeyboardTrigger(at: address, layout: layout, unreservedOnly: true)
    var baseline = self
    baseline.requiresActivationReview = false
    copy.requiresActivationReview = false
    guard copy.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) ==
      baseline.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    copy.requiresActivationReview = true
    return copy
  }

  @inline(never) private func unreservedTextExclusions(
    for route: ImportedKeyboardRoute,
    in proposals: [String: ImportedKeyboardRoute],
  ) throws -> [String] {
    guard route.textDigest != nil, route.claimsSharedPrefix == true, route.keys.count == 2,
          route.allowedBundles.isEmpty, route.excludedBundleIdentifiers == nil,
          let peer = proposals.values.first(where: {
            $0.usesPlaybackEdges && $0.claimsSharedPrefix == true && $0.allowedBundles.isEmpty &&
              $0.keys.first?.signature == route.keys.first?.signature && $0.excludedBundleIdentifiers?.isEmpty == false
          }),
          let excluded = peer.excludedBundleIdentifiers
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    return excluded
  }

  /// Release workflow and route temporaries before compiling shell reservations on a worker stack.
  @inline(never) private func stagingOriginalKeyboardTrigger(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    unreservedOnly: Bool = false,
  ) throws -> Self {
    let workflow = try workflow(at: address)
    @inline(never) func selectedRoute(in proposals: [String: ImportedKeyboardRoute]) throws -> ImportedKeyboardRoute {
      guard workflow.isEnabled, workflowIDCounts[workflow.id] == 1, workflow.importedKeyboardRoute == nil,
            workflow.reviewedOriginalKeyCode == nil,
            workflow.keyboardActivation == nil, workflow.keyboardSequenceActivation == nil,
            workflow.keyboardModeActivation == nil,
            var route = proposals[workflow.id]
      else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
      }

      if unreservedOnly {
        route.excludedBundleIdentifiers = try unreservedTextExclusions(for: route, in: proposals)
      }
      return route
    }
    let route = try selectedRoute(in: legacyKeyboardRoutes(layout: layout, requireMarker: false))

    // A shared prefix may need joint review. Never silently arm a dormant sibling.
    var expected = legacyKeyboardRoutes(layout: layout, requireMarker: true)
    @inline(never) func stageSelection() throws -> Self {
      if let fallback = workflow.reviewedLayoutConversion?.globalFallback {
        expected[fallback.id]?.excludedBundleIdentifiers = [fallback.bundle]
      }
      guard expected.updateValue(route, forKey: workflow.id) == nil
      else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

      var copy = self
      try copy.editWorkflow(at: address) { $0.importedKeyboardRoute = route }
      return copy
    }
    let copy = try stageSelection()
    let path = route.keys.map(\.signature)
    var family: [KeyboardTriggers.Rule] = []
    let staged = copy.legacyKeyboardRoutes(layout: layout, requireMarker: true) { rule in
      if rule.signature == path.first { family.append(rule) }
    }
    guard staged == expected else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    try Self.validateSharedPath(route, id: workflow.id, family: family)
    return copy
  }

  internal static func validateSharedPath(
    _ route: ImportedKeyboardRoute, id: String, family: [KeyboardTriggers.Rule],
  ) throws {
    if route.claimsSharedPrefix == true {
      let path = route.keys.map(\.signature)
      let matcher = KeyboardTriggers.Matcher(rules: family)
      var scopes: [String?] = route.allowedBundles
      if scopes.isEmpty {
        let named = Set(family.flatMap { $0.allowedBundleIdentifiers.union($0.disallowedBundleIdentifiers) })
        scopes = [nil] + named.filter(route.matchesScope)
      }
      guard scopes.allSatisfy({ matcher.canReach(id, path: path, frontmostBundleIdentifier: $0) }) else {
        throw ConfigurationWriter.SaveError.keyboardShortcutConflict
      }
    }
  }

  /// Explain a failed individual preview only when both separate reviews succeed in order.
  func keyboardPrefixReviewHint(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> String? {
    let proposals = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    guard let selected = proposals[address.workflowID], let config = configurations.first else { return nil }

    var roots = Set((selected.guardedIncomingPaths ?? []).compactMap { $0.first?.signature })
    if selected.claimsSharedPrefix == true, let root = selected.keys.first { roots.insert(root.signature) }
    guard !roots.isEmpty else { return nil }

    for group in config.groups {
      for peer in group.workflows where peer.id != address.workflowID && peer.importedKeyboardRoute == nil {
        guard let route = proposals[peer.id], route.claimsSharedPrefix == true, let root = route.keys.first,
              roots.contains(root.signature) else { continue }

        let owner = ConfigurationWriter.WorkflowAddress(
          configurationID: config.id,
          groupID: group.id,
          workflowID: peer.id,
        )
        guard let preview = try? previewOriginalKeyboardTrigger(at: owner, layout: layout),
              (try? preview.file.previewOriginalKeyboardTrigger(at: address, layout: layout)) != nil else { continue }

        return """
        The \(root.display) prefix needs a separate review. One option is “\(peer.name)” in “\(group.name)”. Only \
        import it if you want that workflow, then retry this shortcut. Nothing was imported.
        """
      }
    }
    return nil
  }

  /// Some held prefixes cannot activate until every sibling is reviewed together.
  func previewHeldShortcutFamily(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> (file: Self, shortcuts: [String]) {
    let selected = try workflow(at: address)
    let proposals = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    guard let group = configurations.first?.groups.first(where: { $0.id == address.groupID }),
          selected.importedKeyboardRoute == nil, let owner = proposals[selected.id],
          owner.claimsSharedPrefix != true, owner.leaderKey == true || owner.prefixHoldMilliseconds != nil,
          !owner.allowedBundles.isEmpty,
          let root = owner.keys.first?.signature else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    var expected = legacyKeyboardRoutes(layout: layout, requireMarker: true)
    var copy = self
    var shortcuts: [String] = []
    for peer in group.workflows {
      guard let route = proposals[peer.id], route.keys.first?.signature == root,
            route.allowedBundles == owner.allowedBundles, route.leaderKey == owner.leaderKey,
            route.prefixHoldMilliseconds == owner.prefixHoldMilliseconds,
            route.claimsSharedPrefix != true else { continue }
      guard peer.isEnabled, peer.importedKeyboardRoute == nil, peer.reviewedOriginalKeyCode == nil,
            peer.keyboardActivation == nil, peer.keyboardModeActivation == nil, peer.keyboardSequenceActivation == nil,
            expected.updateValue(route, forKey: peer.id) == nil
      else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

      try copy.editWorkflow(at: .init(
        configurationID: address.configurationID,
        groupID: group.id,
        workflowID: peer.id,
      )) {
        $0.importedKeyboardRoute = route
      }
      shortcuts.append("\(route.keys.map(\.display).joined(separator: " → ")) — \(peer.name)")
    }
    guard shortcuts.count > 1, copy.legacyKeyboardRoutes(layout: layout, requireMarker: true) == expected else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    copy.requiresActivationReview = true
    return (copy, shortcuts)
  }

  mutating func importOriginalKeyboardTriggers(
    in groupID: String,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws {
    guard configurations.count == 1, let g = Self.uniqueIndex(groupID, in: configurations[0].groups) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    let routes = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for w in configurations[0].groups[g].workflows.indices {
      let workflow = configurations[0].groups[g].workflows[w]
      guard let route = routes[workflow.id] else { continue }

      if let saved = workflow.importedKeyboardRoute, !route.expandsMenuScope(of: saved) { continue }

      configurations[0].groups[g].workflows[w].importedKeyboardRoute = route
      requiresActivationReview = true
    }
  }
}
