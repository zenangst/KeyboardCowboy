import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  /// The reviewed exception belongs to the menu, never to the saved global rewrite.
  @inline(never) func resolveConvertedMenu(_ root: KeyboardTriggers.Signature, family: [Claim]) {
    guard family.count == 2, let scoped = family.first(where: { $0.snapshots.fallback != nil }),
          let fallback = scoped.snapshots.fallback, scoped.bundle == fallback.bundle, !scoped.allowsRepeat,
          family
            .allSatisfy({
              $0.eligibleScope && $0.unconditional && !$0.preferred && $0.plainPrefix && $0.path == [root] }),
          continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
          workspaceRootFlags[root.keyCode] == nil,
          let global = family.first(where: { $0.bundle == nil && $0.id == fallback.id }),
          var binding = global.route, binding == global.marker, binding.replacement != nil,
          binding.excludedBundleIdentifiers == nil, let menu = scoped.menu, menu.menuPassthrough == nil,
          !reservedRoots.contains(where: { $0.overlaps(binding) || $0.overlaps(menu) }) else { return }

    if !requireMarker || scoped.marker == menu {
      binding.excludedBundleIdentifiers = [fallback.bundle]
      result[scoped.id] = menu
    }
    result[global.id] = binding
  }

  @inline(never) func resolveNativeBridge(_ winner: Claim, root: KeyboardTriggers.Signature, family: [Claim]) {
    guard let bridge = nativeBridges[winner.id],
          family.allSatisfy({ $0.bundle == nil && $0.unconditional && $0.eligibleScope && !$0.preferred &&
              $0.plainPrefix && $0
              .path == [root] && counts[$0.id] == 1 && ($0.id == winner.id || $0.marker == nil) }),
          workspaceRootFlags[root.keyCode] == nil, wildcardContinuationScopes.isEmpty else { return }

    let key = bridge.key
    let digest = bridge.digest
    var incoming = [ImportedKeyboardRoute.FocusBridge.Incoming]()
    for edge in incomingPaths[root] ?? [] {
      guard let path = edge.path, path.count == 2, path[1].signature == root else { return }

      let guardKey = ImportedKeyboardRoute.FocusBridge.Incoming(prefix: path[0], bundle: edge.bundle)
      if !incoming.contains(guardKey) { incoming.append(guardKey) }
    }
    var route = ImportedKeyboardRoute(keys: [key], bundleIdentifier: nil)
    switch bridge.kind {
    case let .focus(focus):
      route.windowFocusKind = focus
      route.focusBridge = .init(digest: digest, incoming: incoming)
    case let .space(action):
      guard incoming.isEmpty, continuationScopes[root] == nil else { return }

      route.spaceBridge = .init(action: action, digest: digest)
    }
    guard !reservedRoots.contains(where: { $0.overlaps(route) }) else { return }

    if !requireMarker || winner.marker == route { result[winner.id] = route }
  }

  @inline(never) func resolveFallbackOrIdentity(_ root: KeyboardTriggers.Signature, family: [Claim]) -> Bool {
    resolveDesktopFallback(root, family: family) || resolveIdentity(root, family: family)
  }

  private func resolveDesktopFallback(_ root: KeyboardTriggers.Signature, family: [Claim]) -> Bool {
    // Only the last global exact claim can supply the fallback. Never prefer its entire group.
    guard let winner = family.last(where: \.unconditional),
          let bridge = nativeBridges[winner.id], case let .space(action) = bridge.kind,
          family.filter({ !$0.unconditional }).count == 1,
          let conditional = family.first(where: { !$0.unconditional }), let mode = modeClaims[conditional.id],
          family
            .allSatisfy({
              !$0.preferred && $0.bundle == nil && $0.path == [root] && $0.plainPrefix && counts[$0.id] == 1 &&
                ($0.eligibleScope || $0.id == conditional.id) &&
                ($0.id == winner.id || $0.marker == nil || ($0.id == conditional.id && $0.marker?.modeLaunch != nil))
            }),
          continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
          // v3 synthesizes workspace toggles under the originating mode, which must be inactive here.
          workspaceOwners[root.keyCode] == nil || workspaceOwners[root.keyCode] == [conditional.id]
    else { return false }

    let key = bridge.key
    let digest = bridge.digest
    switch action {
    case .desktop, .moveWindowToDesktop: break
    default: return true
    }
    let route = ImportedKeyboardRoute(
      keys: [key],
      bundleIdentifier: nil,
      desktopFallback: .init(
        action: action,
        inactiveModeID: mode,
        archiveDigest: digest,
      ),
    )
    if !requireMarker || winner.marker == route { result[winner.id] = route }
    return true
  }

  private func resolveIdentity(_ root: KeyboardTriggers.Signature, family: [Claim]) -> Bool {
    // Identity mappings can observe a forwarded press after every sequence owner has declined it.
    guard !heldOnly, !shellOnly, root.workflowSignature.flags == 0, continuationScopes[root]?.contains(nil) == true,
          wildcardContinuationScopes.isEmpty, workspaceRootFlags[root.keyCode] == nil,
          let claim = family.first, var route = claim.route, let output = route.replacement,
          claim.marker == nil || claim.marker?.suppressForwardedRepeats == true,
          output.signature == root, output.display == route.keys.first?.display, output.display.count == 1,
          output.display.first?.isLetter == true, !route.allowedBundles.isEmpty,
          route.excludedBundleIdentifiers == nil,
          family.allSatisfy({ $0.id == claim.id && $0.hasExactScope && !$0.preferred && $0.unconditional &&
              $0.path == [root] && $0.plainPrefix && !$0.allowsRepeat }) else { return false }

    route.suppressForwardedRepeats = true
    if !requireMarker || claim.marker == route { result[claim.id] = route }
    return true
  }

  @inline(never) func resolveDirectBinding(_ root: KeyboardTriggers.Signature, family: [Claim]) -> Bool {
    if resolvePassthroughGuard(root, family: family) { return true }
    let single = family.count == 1 && continuationScopes[root] == nil && wildcardContinuationScopes.isEmpty
    let workspace = workspaceRootFlags[root.keyCode]
    if single, let claim = family.first {
      if workspace == nil, install(notifiedReplacements[claim.id], for: claim) { return true }
      let globalPress = !heldOnly && !shellOnly && claim.unconditional && claim.bundle == nil && claim.path == [root]
      if globalPress, workspace == nil, install(lastAppPresses[claim.id], for: claim) { return true }
      let shadowed = workspace?.contains(where: { $0 != root.flags && root.flags & $0 == $0 }) == true
      if !shadowed, install(modePairs[claim.id], for: claim) { return true }
    }
    let scoped = !modeExits.isEmpty && workspace == nil
    if scoped, family.allSatisfy({ $0.bundle != nil && !$0.preferred }) {
      let blocked = continuationScopes[root, default: []].union(wildcardContinuationScopes)
      for claim in family {
        guard let exit = modeExits[claim.id], !blocked.contains(nil), !blocked.contains(claim.bundle),
              family.filter({ $0.bundle == claim.bundle }).count == 1,
              !requireMarker || claim.marker == exit else { continue }

        result[claim.id] = exit
      }
    }
    guard single, workspace == nil, let claim = family.first else { return false }

    return install(timedReplacements[claim.id], for: claim)
  }

  private func resolvePassthroughGuard(_ root: KeyboardTriggers.Signature, family: [Claim]) -> Bool {
    guard !passthroughPaths.isEmpty, let edges = incomingPaths[root], let edge = edges.first,
          let path = passthroughPaths[edge.id], let prefix = path.first?.signature,
          let claim = family.first, var route = claim.route, route.replacement != nil, !claim.fixedOutput,
          !claim.allowsRepeat, !claim.preferred, claim.unconditional, claim.plainPrefix, claim.hasExactScope,
          route.allowedBundles.count == family.count, route.excludedBundleIdentifiers == nil,
          family.allSatisfy({ $0.id == claim.id && $0.path == [root] }),
          edges.allSatisfy({ $0.id == edge.id }), edges.map(\.bundle) == family.map(\.bundle),
          wildcardContinuationScopes.isEmpty, workspaceRootFlags[root.keyCode] == nil,
          workspaceRootFlags[prefix.keyCode] == nil, continuationScopes[prefix] == nil,
          !reviewedCodes.contains(prefix.keyCode),
          !reservedRoots.contains(where: { $0.signature.keyCode == prefix.keyCode }),
          claims[prefix]?.allSatisfy({ peer in
            peer.id == edge.id || (peer.hasExactScope && peer.bundle.map(route.matchesScope) == false)
          }) == true, !reservedRoots.contains(where: { $0.overlaps(route) }) else { return false }

    route.guardedIncomingPaths = [path]
    if !requireMarker || claim.marker == route { result[claim.id] = route }
    return true
  }

  private func install(_ route: ImportedKeyboardRoute?, for claim: Claim) -> Bool {
    guard let route, !requireMarker || claim.marker == route else { return false }

    result[claim.id] = route
    return true
  }
}
