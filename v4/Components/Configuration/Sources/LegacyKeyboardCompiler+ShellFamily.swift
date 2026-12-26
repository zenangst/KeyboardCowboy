import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  /// Keep shell route copies off the worker stack during ordinary archive validation.
  @inline(never) func resolveShellFamily(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    // No individual Shortcut may acquire a prefix. The complete isolated family needs separate grants.
    if family.contains(where: { pinnedLeaves.contains($0.id) && $0.path?.count == 2 }) {
      guard family.count > 1, !installedRoots.contains(root), workspaceRootFlags[root.keyCode] == nil,
            !continuationScopes.keys.contains(where: { $0.workflowSignature == root.workflowSignature }),
            !claims.keys.contains(where: { $0 != root && $0.workflowSignature == root.workflowSignature }),
            !reservedRoots.contains(where: { $0.signature.workflowSignature == root.workflowSignature }),
            Set(family.compactMap { $0.path?.last }).count == family.count,
            family.allSatisfy({ pinnedLeaves.contains($0.id) && $0.path?.count == 2 && $0.route != nil &&
                $0.unconditional && $0.eligibleScope && !$0.preferred && $0.bundle == nil }) else { return }

      for claim in family { result[claim.id] = claim.route }
      return
    }
    if let claim = family.first(where: { pinnedLeaves.contains($0.id) && $0.path == [root] }) {
      guard family.count == 1, !claim.preferred, claim.marker == nil, let route = claim.route,
            workspaceRootFlags[root.keyCode] == nil, continuationScopes[root] == nil,
            !reservedRoots.contains(where: { $0.signature.keyCode == root.keyCode }),
            !root.functionKeyFallbacks.contains(where: { claims[$0] != nil || continuationScopes[$0] != nil })
      else { return }

      result[claim.id] = route
      return
    }
    if resolveApplicationScriptPairs(root, family: family) { return }
    if installedRoots.contains(root) {
      resolveScopedShells(root, family: family)
      resolveGlobalShells(root, family: family)
      return
    }
    resolveUnreservedShells(root, family: family)
  }

  private func resolveApplicationScriptPairs(_ root: KeyboardTriggers.Signature, family: [Claim]) -> Bool {
    let pairs = family.filter { $0.route?.applicationScript != nil }
    guard !pairs.isEmpty, workspaceRootFlags[root.keyCode] == nil, complexContinuationScopes[root] == nil,
          continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
          family.allSatisfy({
            $0.unconditional && $0.hasExactScope && $0.eligibleScope && !$0.preferred && $0.path?.count == 2 &&
              $0.path?.last != root &&
              ($0.marker == nil || $0.marker?.keys.map(\.signature) == $0.path)
          }),
          pairs.allSatisfy({
            guard let route = $0.route, route.keys.count == 2, route.applicationScript != nil,
                  let marker = $0.marker else { return false }

            return marker.keys.map(\.signature) == $0.path && marker.applicationScript == route.applicationScript &&
              marker.claimsSharedPrefix == true
          }),
          Set(pairs.compactMap { $0.path?.last }).count == pairs.count else { return false }

    for claim in pairs {
      guard var route = claim.route else { continue }

      route.claimsSharedPrefix = true
      result[claim.id] = route
    }
    return true
  }

  private func resolveScopedShells(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    // A scoped shell cannot arm a timed Control or untimed button family.
    for claim in family where claim.bundle != nil {
      guard let bundle = claim.bundle, claim.literalShell, claim.eligibleScope, claim.unconditional,
            !claim.preferred,
            let path = claim.path, path.count > 1, var route = claim.route, route.allowedBundles == [bundle],
            family.filter({ $0.bundle == bundle && $0.path?.dropFirst().first == path[1] }).count == 1
      else { continue }

      if route.isolatedShellContinuations != nil {
        resolveIsolatedShell(root, family: family, claim: claim, route: route, bundle: bundle)
        continue
      }
      if let delay = route.prefixHoldMilliseconds, path.count == 2 {
        let peers = reservations.filter { $0.signature == root && $0.allowedBundleIdentifiers == [bundle] }
        guard peers
          .contains(where: {
            $0.isAvailable && !$0.requiresOwnedPrefix && $0.holdDuration == .milliseconds(delay)
          }),
          peers.contains(where: {
            $0.workflowID == claim.id && !$0.isAvailable && !$0.keepLastPartialMatch && !$0
              .retainWhileModifierHeld &&
              $0.holdDuration == .milliseconds(delay) && $0.continuation == [path[1]]
          }) else { continue }

        route.claimsSharedPrefix = true
        result[claim.id] = route
        continue
      }
      guard path.count == 3,
            reservations.contains(where: { owner in
              owner.signature == root && owner.allowedBundleIdentifiers == [bundle] && owner
                .isAvailable && !owner.requiresOwnedPrefix &&
                owner.holdDuration == nil && !owner.retainWhileModifierHeld && !owner.continuation.isEmpty &&
                family.contains { $0.id == owner.workflowID && $0.marker?.reviewedButton != nil }
            }),
            reservations.contains(where: {
              $0.workflowID == claim.id && $0.signature == root && $0.allowedBundleIdentifiers == [bundle] &&
                !$0.isAvailable && $0.holdDuration == nil && !$0.retainWhileModifierHeld && $0.continuation
                .elementsEqual(path.dropFirst())
            }) else { continue }

      route.claimsSharedPrefix = true
      result[claim.id] = route
    }
  }

  private func resolveIsolatedShell(
    _ root: KeyboardTriggers.Signature, family: [Claim], claim: Claim, route: ImportedKeyboardRoute, bundle: String,
  ) {
    guard let path = claim.path, path.count > 1 else { return }

    var route = route
    let peers = reservations.filter {
      $0
        .signature == root &&
        ($0.allowedBundleIdentifiers.isEmpty || $0.allowedBundleIdentifiers.contains(bundle)) &&
        !$0.disallowedBundleIdentifiers.contains(bundle)
    }
    let globals = peers.filter(\.allowedBundleIdentifiers.isEmpty)
    guard peers.contains(where: { $0.workflowID == claim.id && $0.allowedBundleIdentifiers == [bundle] }),
          workspaceRootFlags[root.keyCode] == nil, wildcardContinuationScopes.isDisjoint(with: [
            nil,
            bundle,
          ]),
          continuationScopes[root, default: []].isDisjoint(with: [nil, bundle]),
          !reservedRoots.contains(where: { $0.signature.workflowSignature == root.workflowSignature }),
          family.filter({ $0.bundle == bundle && $0.hasScript }).count == 1,
          family.filter({ $0.bundle == nil || $0.bundle == bundle }).allSatisfy({
            $0.plainPrefix && $0.unconditional && $0.path?.count == 2 && !$0.preferred
          }),
          globals.contains(where: \.isAvailable),
          peers.allSatisfy({ $0.continuation.count == 1 && !$0.endsWithAnyKey && $0.modeIDs.isEmpty &&
              !$0.leaderKey && !$0.keepLastPartialMatch && !$0.retainWhileModifierHeld && $0
              .holdDuration == nil &&
              ($0.allowedBundleIdentifiers.isEmpty || !$0.isAvailable) }),
          peers.filter({ $0.continuation == [path[1]] }).map(\.workflowID) == [claim.id] else { return }

    route.isolatedShellContinuations = Set(globals.map { $0.continuation[0] })
      .sorted { ($0.keyCode, $0.flags) < ($1.keyCode, $1.flags) }
      .map { .init(display: "", code: $0.keyCode, flags: $0.flags) }
    route.claimsSharedPrefix = true
    result[claim.id] = route
  }

  private func resolveGlobalShells(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    let globals = family.filter { $0.bundle == nil }
    for claim in globals {
      let pinned = pinnedLeaves.contains(claim.id)
      guard claim.literalShell || pinned, claim.eligibleScope, claim.unconditional, !claim.preferred,
            let path = claim.path, path.count > 2, var route = claim.route,
            globals.last(where: { $0.path == path })?.id == claim.id,
            !globals
              .contains(where: {
                $0.path != path && ($0.path?.starts(with: path) == true || path.starts(with: $0.path ?? []))
              }),
            (1 ..< path.count)
              .allSatisfy({ length in
                globals.last(where: { $0.path?.starts(with: path.prefix(length)) == true })?
                  .plainPrefix == true }),
            let rule = reservations
              .first(where: { $0.workflowID == claim.id && $0.allowedBundleIdentifiers.isEmpty }),
            !rule.isAvailable, !rule.retainWhileModifierHeld, rule.signature == root,
            rule.continuation.elementsEqual(path.dropFirst()) else { continue }

      if pinned {
        if path.count == 4 {
          guard intactSiblings(root, globals: globals, path: path, rule: rule) else { continue }
        }
        guard rule.holdDuration == nil, globals.filter({ $0.path == path }).count == 1,
              reservations.contains(where: {
                $0.signature == root && $0.allowedBundleIdentifiers.isEmpty && $0.isAvailable && !$0
                  .requiresOwnedPrefix &&
                  !$0.continuation.isEmpty && $0.holdDuration == nil && !$0.retainWhileModifierHeld
              }) else { continue }
      }
      route.claimsSharedPrefix = true
      route.excludedBundleIdentifiers = rule.disallowedBundleIdentifiers.isEmpty ? nil : rule
        .disallowedBundleIdentifiers
        .sorted()
      result[claim.id] = route
    }
  }

  private func intactSiblings(
    _ root: KeyboardTriggers.Signature, globals: [Claim], path: [KeyboardTriggers.Signature],
    rule: KeyboardTriggers.Rule,
  ) -> Bool {
    // Only group intact compiled siblings. A separate native leaf may share the partial.
    let siblings = globals.filter { $0.hasScript && $0.path?.starts(with: path.dropLast()) == true }
    guard siblings.count > 1, Set(siblings.compactMap { $0.path?.last }).count == siblings.count,
          siblings.allSatisfy({ sibling in
            guard let keys = sibling.path, keys.count == 4, pinnedLeaves.contains(sibling.id),
                  sibling.unconditional, sibling.eligibleScope, !sibling.preferred, sibling.route != nil,
                  globals.filter({ $0.path == keys }).count == 1 else { return false }

            return reservations.contains {
              $0.workflowID == sibling.id && $0.signature == root && $0.continuation
                .elementsEqual(keys.dropFirst()) &&
                !$0.isAvailable && $0.allowedBundleIdentifiers.isEmpty && $0
                .disallowedBundleIdentifiers == rule.disallowedBundleIdentifiers &&
                $0.holdDuration == nil && !$0.retainWhileModifierHeld
            }
          }) else { return false }

    return true
  }

  private func resolveUnreservedShells(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    guard workspaceRootFlags[root.keyCode] == nil,
          family.allSatisfy({ $0.unconditional && $0.hasExactScope }) else { return }

    if family.count > 1, family.contains(where: \.preferred) {
      if family.allSatisfy({ $0.path == [root] }) {
        resolveExactShells(root, family: family, retainedGlobalOnly: true)
      }
      return
    }

    if !family.allSatisfy({ $0.path == [root] }) {
      // Only an isolated family of explicit, non-repeating shell pairs can own a prefix.
      guard let first = family.first, !first.preferred, complexContinuationScopes[root] == nil,
            family.allSatisfy({
              $0.eligibleScope && $0.bundle == first.bundle && $0.path?.count == 2 && $0.path?.last != root &&
                $0.marker == nil
            }) else { return }

      for peers in Dictionary(grouping: family, by: \.path).values {
        guard let winner = peers.last, winner.literalShell, var route = winner.route else { continue }

        route.guardedPrecedingKeys = precedingKeys[root]
        result[winner.id] = route
      }
      return
    }
    resolveExactShells(root, family: family)
  }

  private func resolveExactShells(
    _ root: KeyboardTriggers.Signature, family: [Claim], retainedGlobalOnly: Bool = false,
  ) {
    // v3 writes exact entries in saved order and tries the app entry before global.
    // An unsupported or unapproved winner still reserves its scope.
    let scopes = Dictionary(grouping: family, by: \.bundle)
    var winningBundles: [String: (route: ImportedKeyboardRoute, bundles: [String])] = [:]
    for (bundle, peers) in scopes {
      guard let winner = peers.last, var route = winner.route else { continue }

      if retainedGlobalOnly, bundle != nil || !winner.literalShell || winner.marker == nil { continue }

      let continuations = winner.literalShell ? complexContinuationScopes[root, default: []] : continuationScopes[
        root,
        default: [],
      ]
      guard !continuations.contains(nil) else { continue }

      if winner.literalShell { route.guardedPrecedingKeys = precedingKeys[root] }
      if let bundle {
        guard !continuations.contains(bundle),
              !family.contains(where: { $0.marker?.matchesScope(bundle) == true }) else { continue }

        winningBundles[winner.id, default: (route, [])].bundles.append(bundle)
      } else {
        guard peers.allSatisfy(\.eligibleScope) else { continue }

        excludeShellScopes(&route, scopes: scopes, continuations: continuations, root: root, winner: winner)
        guard globalMarkers(in: family, allow: winner, route: route) else { continue }

        result[winner.id] = route
      }
    }
    for (id, entry) in winningBundles {
      let sorted = entry.bundles.sorted()
      result[id] = .init(
        keys: entry.route.keys,
        bundleIdentifier: sorted[0],
        additionalBundleIdentifiers: Array(sorted.dropFirst()),
        guardedPrecedingKeys: entry.route.guardedPrecedingKeys,
      )
    }
  }

  private func globalMarkers(in family: [Claim], allow winner: Claim, route: ImportedKeyboardRoute) -> Bool {
    family.allSatisfy { claim in
      guard let marker = claim.marker, marker.allowedBundles.isEmpty else { return true }

      // A replacement script can ask for review only within its own retained shortcut's coverage.
      return claim.id == winner.id && winner.literalShell && marker.keys == route.keys &&
        marker.allowedBundles == route.allowedBundles &&
        Set(marker.excludedBundleIdentifiers ?? []) == Set(route.excludedBundleIdentifiers ?? []) &&
        marker.scopedScriptPrefixes == route.scopedScriptPrefixes
    }
  }

  private func excludeShellScopes(
    _ route: inout ImportedKeyboardRoute, scopes: [String?: [Claim]], continuations: Set<String?>,
    root: KeyboardTriggers.Signature, winner: Claim,
  ) {
    var excluded = Set(scopes.keys.compactMap(\.self)).union(continuations.compactMap(\.self))
    if !winner.literalShell, let prefixes = scriptPrefixes[root] {
      let guarded = prefixes
        .filter { scopes[$0.key] == nil && uncertainPrefixes[root]?.contains($0.key) != true }
      if !guarded.isEmpty {
        route.scopedScriptPrefixes = guarded
        excluded.subtract(guarded.keys)
      }
    }
    route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
  }
}
