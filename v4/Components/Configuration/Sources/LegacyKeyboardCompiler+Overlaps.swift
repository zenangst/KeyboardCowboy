import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  @inline(never) func resolveMenuOverlaps() {
    result = result.filter { _, route in
      (route.applicationMenu == nil || route.claimsSharedPrefix == true) && !reservedRoots
        .contains { $0.overlaps(route) }
    }
    // A passive two-key guard alone cannot protect a retained leaf after another continuation.
    for entry in controlMenus {
      let claim = entry.claim
      var menu = entry.menu
      let id = entry.id
      guard let bundle = claim.bundle, let key = menu.keys.first,
            !reservedRoots.contains(where: { $0.overlaps(menu) }),
            let leaf = compiledSharedRules.first(where: {
              $0.workflowID == id && $0.allowedBundleIdentifiers == [bundle] && $0
                .continuation == [key.signature] && $0.holdDuration != nil
            }),
            let owner = result.values.first(where: {
              $0.prefixHoldMilliseconds != nil && $0.claimsSharedPrefix == true && $0.allowedBundles == [bundle] &&
                $0.keys.first?.signature == leaf.signature && $0.keys.first?.signature.workflowSignature
                .flags == CGEventFlags.maskControl.rawValue
            }), let first = owner.keys.first else { continue }

      menu.guardedIncomingPaths?.append([first, key])
      menu.dispatchesRepeat = claim.allowsRepeat ? true : nil
      if !requireMarker || claim.marker == menu { result[claim.id] = menu }
    }
    for (claim, var menu) in overlappingMenus {
      guard let root = menu.keys.first?.signature, let owners = globalContinuations[root],
            owners.allSatisfy({ id in
              guard let route = result[id], route.claimsSharedPrefix == true,
                    let first = route.keys.first?.signature, first != root,
                    route.keys.dropFirst().contains(where: { $0.signature == root }),
                    claims[first]?.contains(where: { $0.id == id && $0.marker == route }) == true
              else { return false }

              return menu.allowedBundles.allSatisfy { route.matchesScope($0) }
            }), !reservedRoots.contains(where: { $0.overlaps(menu) }) else { continue }

      menu.requiredSharedContinuations = owners.sorted()
      if !requireMarker || claim.marker == menu { result[claim.id] = menu }
    }
  }

  /// Keep leader snapshots off the stack during archive decoding.
  @inline(never) func resolveOverlappingHolds() {
    let reviewedShared = result.filter { _, route in
      guard route.claimsSharedPrefix == true, let root = route.keys.first?.signature else { return false }

      return claims[root]?.contains(where: { $0.marker == route }) == true
    }
    let session = KeyboardTriggers.SequenceSession(matcher: .init(rules: compiledSharedRules), timeout: .seconds(1))
    var resolved = HeldResolution()
    for peers in overlappingHeld {
      resolveHeld(peers, reviewedShared: reviewedShared, session: session, resolved: &resolved)
    }
    let leaders = resolved.leaders
    let reservations = resolved.reservations
    let leaderFamilies = resolved.leaderFamilies
    for root in claimRoots {
      guard let winners = leaderFamilies[root], winners.allSatisfy({ winner in
        guard let route = leaders[winner.id],
              !reservedRoots.contains(where: { $0.overlaps(route) }) else { return false }

        return !requireMarker || winner.marker == route
      }) else { continue }

      for rule in reservations[root] ?? [] { addSharedRule(rule) }
      for winner in winners { result[winner.id] = leaders[winner.id] }
    }
  }

  private struct HeldResolution {
    var leaders: [String: ImportedKeyboardRoute] = [:]
    var leaderFamilies: [KeyboardTriggers.Signature: [Claim]] = [:]
    var reservations: [KeyboardTriggers.Signature: [KeyboardTriggers.Rule]] = [:]
  }

  private func resolveHeld(
    _ peers: [Claim], reviewedShared: [String: ImportedKeyboardRoute], session: KeyboardTriggers.SequenceSession,
    resolved: inout HeldResolution,
  ) {
    guard let claim = peers.first, let bundle = claim.bundle, let root = claim.path?.first,
          !unguardableGlobalContinuations.contains(root),
          let prefixes = precedingGlobalRoots[root], prefixes.count == 1, let first = prefixes.first, first != root
    else { return }

    // Resolve every saved winner before checking approval. Never borrow another app's leader or fall
    // through to a loser.
    let isLeader = timedSequences[claim.id]?.leaderKey == true
    let winners = isLeader ? Dictionary(grouping: peers, by: \.path).values.compactMap(\.last) : []
    if requireMarker, winners.contains(where: { $0.marker?.allowedBundles.contains(bundle) != true }) { return }

    // A different scoped tap can acquire the prefix without owning this continuation.
    let passive = timedSequences[claim.id]?.generatedKeyboardSequence != nil &&
      !reviewedShared.values.contains(where: { route in
        route.keys.first?.signature == first && route.matchesScope(bundle) &&
          !(route.guardedSharedPlayback == true && route.playbackHoldDuration != nil && route.keys.last?
            .signature != root)
      })
    guard let key = reviewedShared.values
      .compactMap({ (passive ? $0.playbackHoldDuration == nil : $0.matchesScope(bundle)) ? $0.keys.first : nil })
      .filter({ $0.signature == first })
      .min(by: { $0.display < $1.display })
    else { return }

    // A newly reachable menu must not release the other reserved leaves of a scoped leader.
    let menuBranch = timedSequences[claim.id]?.leaderKey == true && reviewedShared.values.contains {
      $0.sharedMenuLeaf == true && $0.matchesScope(bundle) && $0.keys[0].signature == first && $0.keys[1]
        .signature == root
    }
    if !passive, menuBranch || !session.reservesContinuation(
      first,
      followedBy: root,
      bundle: bundle,
      canRunWorkflow: { reviewedShared[$0] != nil },
    ) {
      // A scoped prefix can exclude global destinations without freeing their incoming paths.
      guard timedSequences[claim.id]?.leaderKey == true,
            let blocked = blockedRules(first, root: root, bundle: bundle, reviewedShared: reviewedShared)
      else { return }

      resolved.reservations[root, default: []].append(contentsOf: blocked)
    }
    if isLeader {
      recordLeaders(winners, root: root, bundle: bundle, key: key, resolved: &resolved)
      return
    }
    recordGuarded(peers, passive: passive, key: key)
  }

  private func blockedRules(
    _ first: KeyboardTriggers.Signature, root: KeyboardTriggers.Signature, bundle: String,
    reviewedShared: [String: ImportedKeyboardRoute],
  ) -> [KeyboardTriggers.Rule]? {
    let blocked = compiledSharedRules.compactMap { rule -> KeyboardTriggers.Rule? in
      guard rule.signature == first, rule.continuation.first == root,
            rule.disallowedBundleIdentifiers.contains(bundle),
            !compiledSharedRules.contains(where: {
              $0.signature == first && $0.continuation == rule.continuation && $0.allowedBundleIdentifiers
                .contains(bundle)
            }) else { return nil }

      return .init(
        workflowID: rule.workflowID,
        signature: first,
        allowedBundleIdentifiers: [bundle],
        continuation: rule.continuation,
        allowRepeat: false,
        isAvailable: false,
      )
    }
    let probe = KeyboardTriggers.SequenceSession(
      matcher: .init(rules: compiledSharedRules + blocked),
      timeout: .seconds(1),
    )
    guard probe.reservesContinuation(
      first,
      followedBy: root,
      bundle: bundle,
      canRunWorkflow: { reviewedShared[$0] != nil },
    ) else { return nil }

    return blocked
  }

  private func recordLeaders(
    _ winners: [Claim], root: KeyboardTriggers.Signature, bundle: String, key: ImportedKeyboardRoute.Key,
    resolved: inout HeldResolution,
  ) {
    resolved.leaderFamilies[root, default: []].append(contentsOf: winners)
    for winner in winners {
      guard let saved = timedSequences[winner.id] else { continue }

      let scopes = ((resolved.leaders[winner.id]?.allowedBundles ?? []) + [bundle]).sorted()
      resolved.leaders[winner.id] = .init(
        keys: saved.keys,
        bundleIdentifier: scopes.first,
        additionalBundleIdentifiers: scopes.count > 1 ? Array(scopes.dropFirst()) : nil,
        leaderKey: true,
        requiredSharedPrecedingKey: key,
      )
    }
  }

  private func recordGuarded(_ peers: [Claim], passive: Bool, key: ImportedKeyboardRoute.Key) {
    let guarded = peers.compactMap { peer -> (String, ImportedKeyboardRoute)? in
      guard var route = timedSequences[peer.id],
            !reservedRoots.contains(where: { $0.overlaps(route) }) else { return nil }

      // An excluded shared prefix passes through, but its continuation must not start a hold.
      if passive { route.guardedPrecedingKeys = [key] } else { route.requiredSharedPrecedingKey = key }
      return !requireMarker || peer.marker == route ? (peer.id, route) : nil
    }
    if guarded.count == peers.count { for (id, route) in guarded { result[id] = route } }
  }
}
