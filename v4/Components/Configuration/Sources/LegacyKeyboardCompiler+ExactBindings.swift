import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  private struct TerminalContext {
    let root: KeyboardTriggers.Signature
    let family: [Claim]
    let globals: [Claim]
    let exactGlobals: Bool
    let continuations: Set<String?>
    let guards: [[ImportedKeyboardRoute.Key]]?
    let replacementGuard: [ImportedKeyboardRoute.Key]?
    let byBundle: [String?: [Claim]]
  }

  @inline(never) func resolveExactBindings(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    blockedScopes: Set<String?>,
    protections: IncomingGuards,
  ) {
    let guards = protections.paths
    let replacementGuard = protections.replacement
    // Exact app entries precede global lookup; the last exact in each app owns the key.
    // A mode, dynamic workspace, or unresolved continuation can change that answer.
    let exactGlobals = globals.allSatisfy(\.eligibleScope)
    let workspace = workspaceRootFlags[root.keyCode]?.contains { root.flags & $0 == $0 } == true
    if !heldOnly, !workspace, family.allSatisfy(\.unconditional) {
      let continuations = blockedScopes.union(wildcardContinuationScopes)
      let byBundle = Dictionary(grouping: family, by: \.bundle)
      let context = TerminalContext(
        root: root,
        family: family,
        globals: globals,
        exactGlobals: exactGlobals,
        continuations: continuations,
        guards: guards,
        replacementGuard: replacementGuard,
        byBundle: byBundle,
      )
      // A preferred global wins among globals, not over an exact application binding.
      // Both must reach the ordinary matcher; rewrites run before it.
      let hasPreference = family.contains(where: \.preferred)
      if hasPreference {
        guard exactGlobals, family.allSatisfy({ $0.path == [root] && $0.plainPrefix }),
              family.allSatisfy({ !$0.preferred || ($0.bundle == nil && $0.snapshots.proposed?.replacement == nil) })
        else { return }
      } else {
        resolveRepeatingBindings(
          root,
          family: family,
          globals: globals,
          byBundle: byBundle,
          replacementGuard: replacementGuard,
        )
      }
      for claim in family where claim.scopedTerminal && claim.bundle != nil {
        resolveScopedTerminal(claim, context: context)
      }
      if !hasPreference { resolveGlobalTerminal(context) }
    }
  }

  private func resolveRepeatingBindings(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    byBundle: [String?: [Claim]],
    replacementGuard: [ImportedKeyboardRoute.Key]?,
  ) {
    for claim in family {
      guard var route = repeatingKeys[claim.id], let bundle = claim.bundle,
            byBundle[bundle]?.last?.id == claim.id, globals.isEmpty,
            family.allSatisfy({ $0.hasExactScope && $0.path == [root] }),
            wildcardContinuationScopes.isEmpty else { continue }

      if let replacementGuard {
        route.guardedIncomingPaths = [replacementGuard]
      } else if continuationScopes[root]?.contains(nil) == true {
        continue
      } else if continuationScopes[root]?.contains(bundle) == true {
        guard let prefix = timedPrefixes[root], prefix.bundle == bundle,
              incomingPaths[root]?.count == 1 else { continue }

        route.guardedPrecedingKeys = [prefix.key]
      }
      if !requireMarker || claim.marker == route { result[claim.id] = route }
    }
  }

  private func resolveScopedTerminal(
    _ claim: Claim,
    context: TerminalContext,
  ) {
    guard var route = claim.route, claim.path == [context.root],
          context.exactGlobals || (route.keyboardPairDigest != nil && context.globals.count == 1 &&
            context.globals.first?.route?.replacement != nil &&
            context.globals.first?.route?.excludedBundleIdentifiers != nil)
    else { return }

    var blocked = context.continuations
    var paths = context.guards
    let button = route.reviewedButton?.role == .button && route.followUpButton == nil
    if button, let replacementGuard = context.replacementGuard {
      paths = [replacementGuard]
      blocked.remove(nil)
    }
    if route.keyboardPairDigest != nil, let incoming = guardedIncoming(claim, context: context) {
      paths = incoming
      blocked.remove(claim.bundle)
    }
    guard !blocked.contains(nil),
          route.allowedBundles.allSatisfy({ bundle in
            guard let peers = context.byBundle[bundle] else { return false }

            return !blocked.contains(bundle) && peers.last?.id == claim.id &&
              peers.allSatisfy { $0.path == [context.root] }
          }) else { return }

    route.guardedIncomingPaths = paths
    if !requireMarker || claim.marker == route { result[claim.id] = route }
  }

  private func resolveGlobalTerminal(_ context: TerminalContext) {
    guard context.exactGlobals, let claim = context.globals.last, claim.scopedTerminal,
          claim.path == [context.root],
          context.globals.count == 1 || (claim.route?.reviewedResize != nil &&
            context.globals.allSatisfy { $0.path == [context.root] }),
          var route = claim.route, !context.continuations.contains(nil),
          context.guards == nil || (route.windowFocusKind != nil && context.guards?.allSatisfy { path in
            path.last?.signature == context.root &&
              !path.dropLast().contains { $0.signature == context.root }
          } == true) else { return }

    route.guardedIncomingPaths = context.guards
    let excluded = Set(context.family.compactMap(\.bundle))
      .union(context.continuations.compactMap(\.self))
    route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
    if !requireMarker || claim.marker == route { result[claim.id] = route }
  }

  private func guardedIncoming(_ claim: Claim, context: TerminalContext) -> [[ImportedKeyboardRoute.Key]]? {
    guard context.continuations.contains(claim.bundle), context.guards == nil, wildcardContinuationScopes.isEmpty,
          let incoming = incomingPaths[context.root]?.filter({ $0.bundle == claim.bundle }),
          !incoming.isEmpty, incoming.allSatisfy({ $0.path?.last?.signature == context.root }) else { return nil }

    return incoming.compactMap(\.path)
  }
}
