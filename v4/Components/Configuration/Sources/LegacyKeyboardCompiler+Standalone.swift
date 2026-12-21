import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  /// Keep playback and menu temporaries off the archive decoder's worker stack.
  @inline(never) func resolveStandalonePlayback(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
    resolveGlobalPlayback(root, family: family, continuations: continuations)
    for claim in family where claim.bundle != nil {
      guard var playback = standalonePlayback[claim.id], workspaceRootFlags[root.keyCode] == nil,
            playback.allowedBundles.allSatisfy({ !continuations.contains($0) }),
            family.allSatisfy({ peer in
              if peer.id == claim
                .id || (peer.hasExactScope && peer.bundle.map(playback.matchesScope) == false) { return true }
              // v3's later exact entry wins per app. Never displace a reviewed menu or a prefix.
              return playback.dispatchesRepeat == nil && playback.playbackHoldDuration == nil && peer
                .menu != nil &&
                peer.marker == nil && peer.unconditional && peer.eligibleScope && peer.path == [root] &&
                family.last(where: { $0.bundle == peer.bundle })?.id == claim.id
            }) else { continue }

      if continuations.contains(nil) {
        guard !wildcardContinuationScopes.contains(nil), let incoming = incomingPaths[root],
              let path = incoming.first?.playback, incoming.allSatisfy({ $0.playback == path }) else { continue }

        playback.guardedIncomingPaths = [path]
      }
      if !requireMarker || claim.marker == playback { result[claim.id] = playback }
    }
  }

  @inline(never) func resolveStandaloneMenus(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
    resolveGlobalMenu(root, family: family, continuations: continuations)
    for claim in family where claim.bundle != nil {
      // A workspace can add modifiers, but cannot drop modifiers from its saved chord.
      guard workspaceRootFlags[root.keyCode]?.contains(where: { root.flags & $0 == $0 }) != true,
            claim.path == [root], var menu = claim.menu, !wildcardContinuationScopes.contains(nil),
            menu.allowedBundles.allSatisfy({ bundle in
              family.last(where: { $0.bundle == bundle })?.id == claim.id &&
                family.filter { $0.bundle == nil || $0.bundle == bundle }
                .allSatisfy { $0.unconditional && $0.hasExactScope }
            }) else { continue }

      // A script prefix may pass through without consent. Observe it without acquiring it.
      if continuations == [nil], let path = guardedPath(root, claim: claim, menu: menu) {
        menu.guardedIncomingPaths = [path]
      } else if menu.allowedBundles.contains(where: continuations.contains) {
        guard menu.allowedBundles.count == 1, !continuations.contains(nil), wildcardContinuationScopes.isEmpty,
              menu.menuPassthrough == nil,
              let incoming = incomingPaths[root]?.filter({ $0.bundle == claim.bundle }),
              !incoming.isEmpty,
              incoming
                .allSatisfy({ $0.path == nil || ($0.path?.count == 2 && $0.path?.last?.signature == root) })
        else { continue }

        menu.guardedIncomingPaths = incoming.compactMap(\.path)
        if let unresolved = incoming.first(where: { $0.path == nil }) {
          if incoming.filter({ $0.path == nil }).count == 1, menu.menuHoldDuration == nil {
            controlMenus.append(.init(claim: claim, menu: menu, id: unresolved.id))
          }
          continue
        }
      }
      if continuations.contains(nil), menu.guardedIncomingPaths == nil {
        if menu.menuHoldDuration == nil, menu.menuPassthrough == nil { overlappingMenus.append((claim, menu)) }
      } else if !requireMarker || claim.marker == menu { result[claim.id] = menu }
    }
  }

  private func resolveGlobalPlayback(_ root: KeyboardTriggers.Signature, family: [Claim], continuations: Set<String?>) {
    guard family.count == 1, let claim = family.first, claim.bundle == nil, claim.unconditional, claim.eligibleScope,
          continuations.isEmpty, workspaceRootFlags[root.keyCode] == nil,
          let playback = standalonePlayback[claim.id],
          !requireMarker || claim.marker == playback
    else { return }

    result[claim.id] = playback
  }

  private func resolveGlobalMenu(_ root: KeyboardTriggers.Signature, family: [Claim], continuations: Set<String?>) {
    guard workspaceRootFlags[root.keyCode] == nil, continuations.isEmpty,
          family.allSatisfy({ $0.bundle == nil && $0.eligibleScope && $0.unconditional && $0.path == [root] }),
          let winner = family.last, let menu = winner.menu, !requireMarker || winner.marker == menu
    else { return }

    result[winner.id] = menu
  }

  private func guardedPath(
    _ root: KeyboardTriggers.Signature, claim: Claim, menu: ImportedKeyboardRoute,
  ) -> [ImportedKeyboardRoute.Key]? {
    if let path = scriptPath(root, menu: menu) { return path }
    guard !claim.allowsRepeat, menu.menuHoldDuration == nil,
          menu.menuPassthrough == nil,
          let paths = incomingPaths[root], paths.count > 1,
          let path = paths.first?.playback, let prefix = path.first?.signature,
          (prefix.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && root.workflowSignature
            .flags != prefix.workflowSignature.flags) ||
          (prefix.workflowSignature.flags == CGEventFlags.maskControl.rawValue && paths.first?
            .path == path),
          paths.allSatisfy({ $0.bundle == nil && $0.playback == path }),
          let peers = claims[prefix], peers.last(where: { $0.bundle == nil })?.plainPrefix == true,
          peers.allSatisfy({ peer in
            if let bundle = peer.bundle { return !menu.matchesScope(bundle) }
            // An unrelated delayed sibling cannot retain the Control prefix or own the guarded path.
            let unrelatedControlLeaf = prefix.workflowSignature.flags == CGEventFlags.maskControl
              .rawValue &&
              peer.delayedGlobalPair && peer.path?.count == 2 && peer.path?.last != root && peer
              .marker == nil
            return peer.unconditional && peer
              .eligibleScope && (peer.plainPrefix || unrelatedControlLeaf) && (peer.path?.count ?? 0) > 1 &&
              (peer.path != [prefix, root] || peer.marker == nil)
          })
    else { return nil }

    // Duplicate unreviewed destinations reserve one physical path. Observe it without arming either owner.
    return path
  }

  private func scriptPath(
    _ root: KeyboardTriggers.Signature, menu: ImportedKeyboardRoute,
  ) -> [ImportedKeyboardRoute.Key]? {
    guard let paths = incomingPaths[root], paths.count == 1,
          let path = paths.first?.path, let prefix = path.first, path.count == 2,
          claims[prefix.signature]?.allSatisfy({ $0.scriptPair && $0.unconditional && !$0.preferred }) == true,
          menu.allowedBundles.count == 1, menu.menuHoldDuration == nil, menu.menuPassthrough == nil
    else { return nil }

    return path
  }
}
