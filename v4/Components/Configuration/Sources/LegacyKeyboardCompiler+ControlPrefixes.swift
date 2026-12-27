import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  @inline(never) func resolveControlPrefixes(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    incoming: Set<String?>,
    buttonScopes: inout Set<String>,
  ) {
    resolveControlButtons(root, family: family, incoming: incoming, buttonScopes: &buttonScopes)
    resolveTimedControlRoutes(root, family: family, globals: globals, incoming: incoming)
  }

  private func resolveControlButtons(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    incoming: Set<String?>,
    buttonScopes: inout Set<String>,
  ) {
    guard !heldOnly, !incoming.contains(nil), workspaceRootFlags[root.keyCode] == nil,
          family.contains(where: { scopedButtons[$0.id] != nil }), family.allSatisfy(\.hasExactScope) else { return }

    for (scope, peers) in Dictionary(grouping: family, by: \.bundle) {
      guard let scope, !incoming.contains(scope), peers.contains(where: { scopedButtons[$0.id] != nil }),
            peers.allSatisfy({
              $0.eligibleScope && $0.unconditional && !$0.preferred && $0.plainPrefix && ($0.path?.count ?? 0) >= 2
            }),
            Set(peers.compactMap { $0.path?[1] }).count == peers.count else { continue }

      buttonScopes.insert(scope)
    }
  }

  private func resolveTimedControlRoutes(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    incoming: Set<String?>,
  ) {
    guard globals.isEmpty, !incoming.contains(nil), workspaceRootFlags[root.keyCode] == nil,
          family.contains(where: { timedControlLeaves[$0.id] != nil }) else { return }

    for (scope, peers) in scopedFamilies(in: family) {
      guard !incoming.contains(scope), let delay = peers.last?.controlDelay, delay > 0,
            peers.allSatisfy({ !$0.preferred && ($0.controlDelay == 0 || $0.controlDelay == delay) }),
            Set(peers.compactMap { $0.path?[1] }).count == peers.count,
            peers.contains(where: { timedControlLeaves[$0.id] != nil }) else { continue }

      resolveTimedControlPeers(peers, root: root, scope: scope, delay: delay)
    }
  }

  private func resolveTimedControlPeers(
    _ peers: [Claim],
    root: KeyboardTriggers.Signature,
    scope: String,
    delay: Int,
  ) {
    let ownsRoot = !requireMarker ||
      peers.contains { $0.marker != nil && $0.marker == timedControlLeaves[$0.id] }
    for peer in peers {
      guard let path = peer.path else { continue }

      let route = timedControlLeaves[peer.id] ?? (ownsRoot ? nestedMenus[peer.id] : nil)
      let reviewed = route != nil && (!requireMarker || peer.marker == route)
      if reviewed { result[peer.id] = route }
      addSharedRule(.init(
        workflowID: peer.id,
        signature: root,
        allowedBundleIdentifiers: [scope],
        continuation: Array(path.dropFirst()),
        allowRepeat: false,
        holdDuration: .milliseconds(delay),
        keepLastPartialMatch: peer.keepsControlPrefix,
        isAvailable: reviewed,
        requiresOwnedPrefix: nestedMenus[peer.id] != nil,
      ))
    }
  }

  @inline(never) func resolveTimedSequences(_ root: KeyboardTriggers.Signature, family: [Claim], globals: [Claim]) {
    resolveScopedExactReplacements(root, family: family)
    resolveTimedSequenceFamilies(root, family: family, globals: globals)
    resolveGlobalOpenSequence(root, family: family, globals: globals)
  }

  private func resolveScopedExactReplacements(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    guard family.allSatisfy({ $0.hasExactScope && $0.unconditional && !$0.preferred }),
          workspaceRootFlags[root.keyCode] == nil
    else { return }

    let blocked = continuationScopes[root, default: []].union(wildcardContinuationScopes)
    for claim in family {
      guard let route = scopedExactReplacements[claim.id], !blocked.contains(nil),
            route.allowedBundles.allSatisfy({ bundle in
              !blocked.contains(bundle) && family.last(where: { $0.bundle == bundle })?.id == claim.id
            }), !requireMarker || claim.marker == route else { continue }

      result[claim.id] = route
    }
  }

  private func resolveTimedSequenceFamilies(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
  ) {
    guard family.contains(where: { timedSequences[$0.id] != nil }), globals.isEmpty,
          !family.contains(where: \.preferred), workspaceRootFlags[root.keyCode] == nil
    else { return }

    let blocked = continuationScopes[root, default: []].union(wildcardContinuationScopes)
    for (scope, peers) in scopedFamilies(in: family) {
      guard !blocked.contains(scope), !wildcardContinuationScopes.contains(nil),
            let first = peers.first.flatMap({ timedSequences[$0.id] }) else { continue }

      // The first partial owns leader timing; the last exact path owns the destination.
      if first.leaderKey == true {
        guard blocked.contains(nil), peers.allSatisfy({ peer in
          timedSequences[peer.id] != nil && peer.path?.allSatisfy { $0.workflowSignature.flags == 0 } == true
        }) else { continue }

        overlappingHeld.append(peers)
        continue
      }
      guard Set(peers.compactMap(\.path)).count == peers.count,
            peers.allSatisfy({ peer in
              guard let route = timedSequences[peer.id],
                    route.prefixHoldMilliseconds == first.prefixHoldMilliseconds,
                    (route.generatedKeyboardSequence != nil) == (first.generatedKeyboardSequence != nil)
              else { return false }

              return blocked.contains(nil) || !requireMarker || peer.marker == route
            }) else { continue }

      if blocked.contains(nil) {
        overlappingHeld.append(peers)
      } else { for peer in peers { result[peer.id] = timedSequences[peer.id] } }
    }
  }

  private func scopedFamilies(in family: [Claim]) -> [(String, [Claim])] {
    let byScope = Dictionary(grouping: family, by: \.bundle)
    var seen: Set<String> = []
    return family.compactMap { claim in
      guard let scope = claim.bundle, seen.insert(scope).inserted, let peers = byScope[scope] else { return nil }

      return (scope, peers)
    }
  }

  private func resolveGlobalOpenSequence(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
  ) {
    // v3 looks up the first stroke in the app cache before trying the global sequence.
    guard globals.count == 1, let claim = globals.first, var route = claim.globalOpenSequence,
          claim.eligibleScope, family.allSatisfy(\.unconditional), !family.contains(where: \.preferred),
          workspaceRootFlags[root.keyCode] == nil
    else { return }

    let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
    if !continuations.contains(nil) {
      let excluded = Set(family.compactMap(\.bundle)).union(continuations.compactMap(\.self))
      route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
      if !requireMarker || claim.marker == route { result[claim.id] = route }
    }
  }
}
