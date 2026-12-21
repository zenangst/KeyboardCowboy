import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  private struct OverlapContext {
    let root: KeyboardTriggers.Signature
    let family: [Claim]
    let scopes: [String?: [Claim]]
    let mixedScopes: Bool
    let replacementGuard: [ImportedKeyboardRoute.Key]?
  }

  @inline(never) func resolveGlobalScope(
    _ context: Family,
    surviving: [Claim],
    scopes: inout [String?: [Claim]],
    mixedScopes: Bool,
  ) -> Bool {
    let root = context.root
    let family = context.claims
    let globals = context.globals
    let incoming = context.incoming
    if resolveGlobalSystemScope(root, surviving: surviving, scopes: scopes) { return true }
    // A complete scoped Hide sequence owns its prefix before a global partial in v3.
    resolveScopedHideRoutes(root, family: family, surviving: surviving, scopes: scopes)
    resolveGlobalReplacement(root, family: family, globals: globals)
    let excluded = scopes[nil]?.contains { $0.route?.excludedBundleIdentifiers != nil } == true
    if let globals = scopes[nil], mixedScopes || excluded {
      // Scoped cache entries (including unsupported actions and partial matches) win before global lookup.
      resolveExcludedGlobalReplacement(globals, surviving: surviving, scopes: scopes)
      // An exact app row also wins over an unsupported global terminal. Unknown scopes,
      // user modes and preferred-group overrides cannot establish that precedence.
      guard mixedScopes,
            globals
              .allSatisfy({ $0.path == [root] && ($0.eligibleScope || $0.route?.excludedBundleIdentifiers != nil)
              }),
            family.allSatisfy(\.unconditional),
            !family.contains(where: \.preferred) else { return true }

      // A double press uses playback edges only inside an exclusion of the winning replacement.
      resolveDoublePlayback(root, family: family, globals: globals, incoming: incoming, scopes: scopes)
      scopes.removeValue(forKey: nil)
    }

    return false
  }

  private func resolveGlobalSystemScope(
    _ root: KeyboardTriggers.Signature,
    surviving: [Claim],
    scopes: [String?: [Claim]],
  ) -> Bool {
    guard scopes.count > 1, let global = scopes[nil]?.first, var route = global.route,
          continuationScopes[root, default: []].isEmpty, wildcardContinuationScopes.isEmpty,
          scopes.values.allSatisfy({ $0.count == 1 }),
          surviving.allSatisfy({
            $0.eligibleScope && $0.unconditional && $0.path == [root] && $0.route?.systemAction != nil
          }) else { return false }

    route.excludedBundleIdentifiers = scopes.keys.compactMap(\.self).sorted()
    for claim in surviving {
      let scoped = claim.bundle == nil ? route : claim.route
      if !requireMarker || claim.marker == scoped { result[claim.id] = scoped }
    }
    return true
  }

  private func resolveScopedHideRoutes(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    surviving: [Claim],
    scopes: [String?: [Claim]],
  ) {
    guard !family.contains(where: \.preferred), family.allSatisfy(\.unconditional),
          scopes[nil]?.allSatisfy(\.eligibleScope) != false else { return }

    let blocked = otherPrefixScopes[root, default: []].union(wildcardContinuationScopes)
    for claim in surviving {
      guard let route = claim.route, route.application != nil, route.keys.count == 2, !blocked.contains(nil),
            route.allowedBundles.allSatisfy({ !blocked.contains($0) && scopes[$0]?.count == 1 }),
            !requireMarker || claim.marker == route else { continue }

      result[claim.id] = route
    }
  }

  private func resolveGlobalReplacement(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
  ) {
    guard !heldOnly, globals.count > 1, let winner = globals.last, var route = winner.route,
          route.replacement != nil, globals.allSatisfy({ $0.eligibleScope && $0.path == [root] }),
          family.allSatisfy(\.unconditional), !family.contains(where: \.preferred),
          wildcardContinuationScopes.isEmpty else { return }

    let continuations = continuationScopes[root, default: []]
    guard !continuations.contains(nil) else { return }

    let excluded = Set(family.compactMap(\.bundle)).union(continuations.compactMap(\.self))
    route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
    if !requireMarker || winner.marker == route { result[winner.id] = route }
  }

  private func resolveExcludedGlobalReplacement(
    _ globals: [Claim],
    surviving: [Claim],
    scopes: [String?: [Claim]],
  ) {
    guard globals.count == 1, let claim = globals.first, var route = claim.route, route.replacement != nil,
          surviving.allSatisfy(\.unconditional) else { return }

    let scoped = Set(scopes.keys.compactMap(\.self))
    guard Set(route.excludedBundleIdentifiers ?? []).isSubset(of: scoped) else { return }

    route.excludedBundleIdentifiers = scoped.sorted()
    if !requireMarker || claim.marker == route { result[claim.id] = route }
  }

  private func resolveDoublePlayback(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    incoming: Set<String?>,
    scopes: [String?: [Claim]],
  ) {
    guard !heldOnly, let winner = globals.last, let binding = result[winner.id], binding.replacement != nil,
          workspaceRootFlags[root.keyCode] == nil, !incoming.contains(nil), family.allSatisfy(\.hasExactScope)
    else { return }

    for claim in family {
      guard let route = doublePlayback[claim.id], let bundle = claim.bundle, !binding.matchesScope(bundle),
            !incoming.contains(bundle), scopes[bundle]?.count == 1,
            !requireMarker || claim.marker == route else { continue }

      result[claim.id] = route
      addSharedRule(.init(
        workflowID: claim.id,
        signature: root,
        allowedBundleIdentifiers: [bundle],
        continuation: [root],
        allowRepeat: false,
      ))
    }
  }

  @inline(never) func resolveOverlappingScopes(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    scopes: [String?: [Claim]],
    mixedScopes: Bool,
    replacementGuard: [ImportedKeyboardRoute.Key]?,
  ) {
    let context = OverlapContext(
      root: root,
      family: family,
      scopes: scopes,
      mixedScopes: mixedScopes,
      replacementGuard: replacementGuard,
    )
    for overlapping in scopes.values {
      // A complete family must not overwrite a guarded bridge with unguarded direct routes.
      guard !overlapping
        .contains(where: { $0.route?.switchSpaceBundleIdentifier != nil || $0.route?.wrapperOpen != nil })
      else { continue }

      resolveOverlappingScope(overlapping, context: context)
    }
  }

  private func resolveOverlappingScope(_ overlapping: [Claim], context: OverlapContext) {
    if resolveGuardedReplacement(overlapping, context: context) { return }
    if resolveExactOverlap(overlapping, root: context.root, family: context.family,
                           scopes: context.scopes, mixedScopes: context.mixedScopes) { return }
    guard !context.mixedScopes, validOverlappingPaths(overlapping) else { return }

    resolveOverlappingClaims(overlapping, root: context.root, family: context.family, scopes: context.scopes)
  }

  private func resolveGuardedReplacement(_ overlapping: [Claim], context: OverlapContext) -> Bool {
    guard !context.mixedScopes, !heldOnly, let winner = overlapping.last, var route = winner.route,
          route.replacement != nil, !route.allowedBundles.isEmpty, let path = context.replacementGuard,
          winner.fixedOutput || route.additionalBundleIdentifiers != nil || overlapping.count > 1,
          workspaceRootFlags[context.root.keyCode] == nil, !context.family.contains(where: \.preferred),
          context.family.allSatisfy({ $0.unconditional && $0.hasExactScope && $0.path == [context.root] }),
          route.allowedBundles.allSatisfy({ context.scopes[$0]?.last?.id == winner.id }) else { return false }

    route.guardedIncomingPaths = [path]
    if !requireMarker || winner.marker == route { result[winner.id] = route }
    return true
  }

  private func resolveExactOverlap(
    _ overlapping: [Claim],
    root: KeyboardTriggers.Signature,
    family: [Claim],
    scopes: [String?: [Claim]],
    mixedScopes: Bool,
  ) -> Bool {
    guard let winner = overlapping.last, let route = winner.route, !route.allowedBundles.isEmpty,
          (!mixedScopes && winner.fixedOutput) ||
          (route.replacement != nil && !family.contains(where: \.preferred) && (mixedScopes || overlapping.count > 1))
    else { return false }

    let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
    guard !continuations.contains(nil), route.allowedBundles.allSatisfy({ bundle in
      guard let peers = scopes[bundle], !continuations.contains(bundle) else { return false }

      return peers.last?.id == winner.id && peers.allSatisfy { $0.unconditional && $0.path == [root] }
    }), !requireMarker || winner.marker == route else { return true }

    result[winner.id] = route
    return true
  }

  private func validOverlappingPaths(_ overlapping: [Claim]) -> Bool {
    let paths = Set(overlapping.compactMap { $0.route?.keys.map(\.signature) })
    return (!requireMarker || overlapping.allSatisfy { $0.marker == $0.route }) &&
      paths.count == overlapping.count &&
      !paths.contains(where: { path in
        (1 ..< path.count).contains { paths.contains(Array(path.prefix($0))) }
      })
  }

  private func resolveOverlappingClaims(
    _ overlapping: [Claim],
    root: KeyboardTriggers.Signature,
    family: [Claim],
    scopes: [String?: [Claim]],
  ) {
    for claim in overlapping {
      if claim.route?.application != nil { continue }
      if claim.scopedTerminal, claim.path == [root], !family.contains(where: \.preferred) { continue }
      if let route = claim.route, route.additionalBundleIdentifiers != nil {
        let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
        guard !continuations.contains(nil),
              route.allowedBundles.allSatisfy({
                scopes[$0]?.count == 1 && scopes[$0]?.first?.id == claim.id && !continuations.contains($0)
              }) else { continue }
      }
      result[claim.id] = claim.route
    }
  }
}
