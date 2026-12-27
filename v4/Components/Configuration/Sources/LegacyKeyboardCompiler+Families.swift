import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  /// Resolve script reservations only after ordinary ownership is known.
  @inline(never) func resolveFamilies() {
    for root in claimRoots where !reviewedCodes.contains(root.keyCode) {
      var family = claims[root, default: []]

      if !heldOnly, !shellOnly, family.contains(where: { $0.snapshots.fallback != nil }) {
        resolveConvertedMenu(root, family: family)
        continue
      }
      if let winner = family.last, nativeBridges[winner.id] != nil {
        resolveNativeBridge(winner, root: root, family: family)
        if result[winner.id] != nil { continue }
      }
      if resolveFallbackOrIdentity(root, family: family) { continue }
      if resolveDirectBinding(root, family: family) { continue }
      if shellOnly {
        resolveShellFamily(root, family: family)
        continue
      }
      if !heldOnly, !family.contains(where: \.preferred) {
        resolveStandalonePlayback(root, family: family)
        resolveStandaloneMenus(root, family: family)
      }
      excludeSharedReplacements(root, family: &family)
      let globals = family.filter { $0.bundle == nil }
      // Keep an app's distinct root (including timed and exact owners) and an incoming
      // continuation out of the global projection. Those contexts retain their saved bindings.
      let incoming = otherPrefixScopes[root, default: []].union(wildcardContinuationScopes)
      if family.contains(where: { $0.route?.navigationMacro != nil }) {
        guard family.count == 1, let claim = globals.first, claim.eligibleScope, claim.unconditional,
              !claim.preferred, claim.plainPrefix, incoming.isEmpty, workspaceRootFlags[root.keyCode] == nil,
              let route = claim.route, !requireMarker || claim.marker == route else { continue }

        result[claim.id] = route
        continue
      }
      let context = Family(root: root, claims: family, globals: globals, incoming: incoming)
      resolvePrefixes(context)
      resolveRemaining(context)
    }
  }

  private func excludeSharedReplacements(_ root: KeyboardTriggers.Signature, family: inout [Claim]) {
    // A single global application action may own the root outside every scoped claim.
    // Also exclude unresolved sequence continuations: their prefixes may have passed through.
    if !heldOnly, family.count != 1 || continuationScopes[root] != nil || !wildcardContinuationScopes.isEmpty {
      for index in family.indices {
        guard family[index].fixedOutput, family[index].bundle == nil,
              family[index].route?.replacement != nil else { continue }

        family[index].direct = false
      }
    }
  }

  struct Family {
    let root: KeyboardTriggers.Signature
    let claims: [Claim]
    let globals: [Claim]
    let incoming: Set<String?>
  }

  func resolvePrefixes(_ context: Family) {
    let root = context.root
    let family = context.claims
    let globals = context.globals
    let incoming = context.incoming
    var buttonScopes = Set<String>()
    resolveControlPrefixes(root, family: family, globals: globals, incoming: incoming, buttonScopes: &buttonScopes)
    let handles = handlesFunctionFamily(root, family: family, globals: globals, incoming: incoming)
    if handles {
      resolveFunctionFamily(root, family: family, globals: globals, incoming: incoming, buttonScopes: buttonScopes)
    }
    resolveTimedSequences(root, family: family, globals: globals)
    resolveSharedPrefixes(context, buttonScopes: buttonScopes, handlesFunctionFamily: handles)
  }

  struct IncomingGuards {
    let paths: [[ImportedKeyboardRoute.Key]]?
    let replacement: [ImportedKeyboardRoute.Key]?
  }

  func resolveRemaining(_ context: Family) {
    let root = context.root
    let family = context.claims
    let globals = context.globals
    // A standalone action can share a key with a continuation only when every incoming global path is known.
    var blockedScopes = continuationScopes[root, default: []]
    var guards: [[ImportedKeyboardRoute.Key]]?
    var replacementGuard: [ImportedKeyboardRoute.Key]?
    if blockedScopes.contains(nil), wildcardContinuationScopes.isEmpty, let incoming = incomingPaths[root] {
      let global = incoming.filter { $0.bundle == nil }
      let paths = global.compactMap(\.path)
      // Duplicate global claims still describe one physical path. Never rewrite its second stroke.
      if let path = paths.first, path.count == 2, incoming.allSatisfy({ $0.bundle == nil && $0.path == path }) {
        replacementGuard = path
      }
      let functionRoot = root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue
      if functionRoot, !paths.isEmpty, paths.count == global.count {
        guards = paths.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        // Scoped copies of the same physical sequence are covered by the same guard.
        blockedScopes = Set(incoming.filter { !paths.contains($0.path ?? []) }.map(\.bundle))
      }
    }
    resolveExactBindings(root, family: family, globals: globals, blockedScopes: blockedScopes,
                         protections: .init(paths: guards, replacement: replacementGuard))
    guard !family.contains(where: \.preferred), globals.count == 1, let global = globals.first,
          var route = global.route, route.switchSpaceBundleIdentifier != nil
    else {
      resolveScopes(context, replacementGuard: replacementGuard)
      return
    }
    guard workspaceRootFlags[root.keyCode] == nil, !blockedScopes.contains(nil) else { return }

    let excluded = Set(family.compactMap(\.bundle)).union(blockedScopes.compactMap(\.self))
    route.guardedIncomingPaths = guards
    route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
    if global.marker == route || !requireMarker { result[global.id] = route }
  }

  func resolveScopes(_ context: Family, replacementGuard: [ImportedKeyboardRoute.Key]?) {
    let family = context.claims
    let root = context.root
    // Keep unresolved paths and prefix conflicts in the conservative family check below.
    // Dominance is independent of action support: an unsupported winner must still block its loser.
    let surviving = family.enumerated()
      .filter { index, claim in
        guard !preferred.isEmpty, let path = claim.path else { return true }

        return !family.enumerated().contains { otherIndex, other in
          guard otherIndex != index, other.preferred, other.eligibleScope, other.path == path,
                other.bundle == nil || other.bundle == claim.bundle else { return false }

          if !claim.preferred { return true }
          // In one tier the app-specific rule wins, then the last rule in saved order.
          return other.bundle == claim.bundle && otherIndex > index && claim.eligibleScope
        }
      }
      .map(\.element)
    // A dynamic workspace can synthesize other modifiers on this code. Only a preferred,
    // unconditional terminal owns this exact signature across every workspace app and mode.
    if let workspaceFlags = workspaceRootFlags[root.keyCode] {
      resolveWorkspaceReplacements(context, workspaceFlags: workspaceFlags)
      guard surviving.count == 1, let winner = surviving.first, winner.preferred, winner.eligibleScope,
            winner.bundle == nil, winner.path == [root] else { return }
    }
    if heldOnly,
       surviving.count != family.count || surviving
         .contains(where: { $0.route == nil || $0.bundle != nil || !$0.unconditional }) { return }
    var scopes = Dictionary(grouping: surviving, by: \.bundle)
    let mixedScopes = scopes[nil] != nil && scopes.count > 1
    if resolveGlobalScope(context, surviving: surviving, scopes: &scopes, mixedScopes: mixedScopes) { return }
    resolveOverlappingScopes(
      root,
      family: family,
      scopes: scopes,
      mixedScopes: mixedScopes,
      replacementGuard: replacementGuard,
    )
  }

  private func resolveWorkspaceReplacements(_ context: Family, workspaceFlags: Set<UInt64>) {
    let root = context.root
    let family = context.claims
    // A v3 workspace toggle adds flags; it cannot match a chord missing a workspace modifier.
    guard !heldOnly, !workspaceFlags.contains(where: { root.flags & $0 == $0 }),
          !family.contains(where: \.preferred),
          family.allSatisfy(\.unconditional), continuationScopes[root] == nil,
          wildcardContinuationScopes.isEmpty else { return }

    for claim in family {
      guard let route = claim.route, route.replacement != nil, route.excludedBundleIdentifiers == nil,
            family.allSatisfy({ other in
              if other.id == claim.id { return true }
              guard let bundle = other.bundle, !route.allowedBundles.isEmpty else { return false }

              return !route.allowedBundles.contains(bundle)
            }),
            !requireMarker || claim.marker == route else { continue }

      result[claim.id] = route
    }
  }
}
