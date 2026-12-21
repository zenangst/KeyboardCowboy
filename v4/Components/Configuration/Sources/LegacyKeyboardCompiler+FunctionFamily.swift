import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  private struct FunctionFamilyContext {
    let root: KeyboardTriggers.Signature
    let family: [Claim]
    let globals: [Claim]
    let incoming: Set<String?>
    let scoped: [String?: [Claim]]
    let incomingApps: Set<String>
    let ownedScopes: Set<String>
    let reservedScopes: Set<String>
    let menuOwners: [String?: KeyboardTriggers.Signature]
    let retain: Bool
    let timedMenus: [String?: Int]
    let buttonScopes: Set<String>
  }

  func handlesFunctionFamily(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    incoming: Set<String?>,
  ) -> Bool {
    guard !heldOnly, root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue,
          globals.count > 1, globals.contains(where: \.functionDestination), globals.last?.plainPrefix == true,
          globals.allSatisfy({ $0.eligibleScope && ($0.path?.count ?? 0) > 1 }),
          family.allSatisfy({ $0.hasExactScope && $0.unconditional && $0.path != nil }),
          family.filter(\.preferred).allSatisfy({ preferred in
            guard let path = preferred.path else { return false }

            return !globals
              .contains {
                $0.functionDestination && ($0.path?.starts(with: path) == true || path.starts(with: $0.path ?? []))
              }
          }),
          !incoming.contains(nil), workspaceRootFlags[root.keyCode] == nil
    else { return false }

    return true
  }

  /// Keep per-family route copies off the archive decoder's worker stack.
  @inline(never) func resolveFunctionFamily(
    _ root: KeyboardTriggers.Signature,
    family: [Claim],
    globals: [Claim],
    incoming: Set<String?>,
    buttonScopes: Set<String>,
  ) {
    let scoped = Dictionary(grouping: family.filter { $0.bundle != nil }, by: \.bundle)
    let incomingApps = Set(incoming.compactMap(\.self))
    // A reviewed scoped Hide owns an ordinary partial. Other exact children in
    // that app still fall back to the global path when the app has no override.
    let ownedScopes = Set(scoped.compactMap { bundle, peers -> String? in
      guard let bundle, !incomingApps.contains(bundle), peers.count == 1, let owner = peers.first,
            owner.plainPrefix, owner.path?.count == 2, owner.route?.application != nil,
            owner.marker == owner.route else { return nil }

      return bundle
    })
    let reservedScopes = Set(family.compactMap(\.bundle)).subtracting(ownedScopes).union(incomingApps)
    // A single exact scoped system action owns the press, not the global Fn partial.
    for (scope, peers) in scoped {
      guard let scope, !incomingApps.contains(scope), peers.count == 1, let claim = peers.first,
            claim.eligibleScope, !claim.preferred, claim.path == [root], claim.plainPrefix,
            var route = claim.route, route.systemAction != nil else { continue }

      route.overridesFunctionPrefix = true
      if !requireMarker || claim.marker == route { result[claim.id] = route }
    }
    // The scoped rule owns the first stroke. A global menu may complete a
    // different branch, but cannot arm the root if the scoped rule is unavailable.
    let menuOwners = scoped.compactMapValues { peers -> KeyboardTriggers.Signature? in
      guard peers.count == 1, let owner = peers.first, owner.plainPrefix,
            owner.menu != nil || owner.sharedDestinationSequence?.dispatchesRepeat == true,
            let path = owner.path, path.count > 1 else { return nil }

      return path[1]
    }
    let retain = globals.contains(where: \.applicationDestination)
    // The last scoped partial owns timing even when its action is unavailable.
    let timedMenus = scoped.compactMapValues { peers -> Int? in
      guard let delay = peers.last?.timedFunctionDelay, delay > 0,
            peers.contains(where: { functionLeaves[$0.id]?.menuHoldDuration != nil }),
            peers.allSatisfy({ !$0.preferred && $0.timedFunctionDelay == delay }),
            Set(peers.compactMap { $0.path?[1] }).count == peers.count else { return nil }

      return delay
    }
    let context = FunctionFamilyContext(
      root: root,
      family: family,
      globals: globals,
      incoming: incoming,
      scoped: scoped,
      incomingApps: incomingApps,
      ownedScopes: ownedScopes,
      reservedScopes: reservedScopes,
      menuOwners: menuOwners,
      retain: retain,
      timedMenus: timedMenus,
      buttonScopes: buttonScopes,
    )
    resolveGlobalFunctionLeaves(context)
    resolveScopedFunctionLeaves(context)
  }

  private func resolveGlobalFunctionLeaves(_ context: FunctionFamilyContext) {
    for claim in context.globals {
      resolveGlobalFunctionLeaf(claim, context: context)
    }
  }

  private func resolveGlobalFunctionLeaf(
    _ claim: Claim,
    context: FunctionFamilyContext,
  ) {
    guard let path = claim.path else { return }

    let globals = context.globals
    let retain = context.retain
    let shadowed = context.ownedScopes.filter { scope in
      context.scoped[scope]?.contains { $0.path == path } == true
    }
    var excluded = context.reservedScopes.union(shadowed)
    var route = claim.functionDestination ? claim.route : nil
    let overlaps = globals.contains { peer in
      peer.path != path && (peer.path?.starts(with: path) == true || path.starts(with: peer.path ?? []))
    }
    if let leaf = functionLeaves[claim.id], claim.plainPrefix || leaf.modeSwitch != nil, !overlaps {
      route = leaf
    }
    if !retain, claim.menu?.sharedMenuLeaf == true, claim.plainPrefix, !overlaps {
      route = claim.menu
      excluded = excluded.filter {
        context.incomingApps.contains($0) || context.menuOwners[$0] == nil || context.menuOwners[$0] == path[1]
      }
    }
    for length in 1 ..< path.count {
      let owner = globals.last { $0.path?.starts(with: path.prefix(length)) == true }
      if owner?.plainPrefix != true { route = nil }
    }
    if globals.last(where: { $0.path == path })?.id != claim.id { route = nil }
    route?.claimsSharedPrefix = true
    route?.retainWhileModifierHeld = retain ? true : nil
    route?.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
    if requireMarker, let saved = claim.marker, route?.expandsMenuScope(of: saved) == true {
      route = saved
      excluded = Set(saved.excludedBundleIdentifiers ?? [])
    }
    let approved = route != nil && (!requireMarker || claim.marker == route)
    if approved { result[claim.id] = route }
    addFunctionRule(claim, context: context, route: route, excluded: excluded, approved: approved)
  }

  private func addFunctionRule(
    _ claim: Claim,
    context: FunctionFamilyContext,
    route: ImportedKeyboardRoute?,
    excluded: Set<String>,
    approved: Bool,
  ) {
    guard let path = claim.path else { return }

    addSharedRule(.init(
      workflowID: claim.id,
      signature: context.root,
      disallowedBundleIdentifiers: excluded,
      continuation: Array(path.dropFirst()),
      allowRepeat: false,
      isAvailable: approved,
      requiresOwnedPrefix: route?.isApplicationBridgeLeaf == true || route?.sharedMenuLeaf == true ||
        functionLeaves[claim.id] != nil,
      retainWhileModifierHeld: context.retain,
    ))
    if context.retain, !excluded.isEmpty {
      addSharedRule(.init(
        workflowID: claim.id,
        signature: context.root,
        allowedBundleIdentifiers: excluded,
        continuation: Array(path.dropFirst()),
        allowRepeat: false,
        isAvailable: false,
      ))
    }
  }

  private func resolveScopedFunctionLeaves(_ context: FunctionFamilyContext) {
    for claim in context.family where claim.bundle != nil {
      resolveScopedFunctionLeaf(claim, context: context)
    }
  }

  private func resolveScopedFunctionLeaf(
    _ claim: Claim,
    context: FunctionFamilyContext,
  ) {
    guard let path = claim.path, path.count > 1, let bundle = claim.bundle else { return }

    let scoped = context.scoped
    let incoming = context.incoming

    let hide = claim.route?.application != nil && claim.route == claim.marker && !incoming.contains(bundle)
    var menu = claim.menu
    menu?.claimsSharedPrefix = true
    var generated = claim.sharedDestinationSequence
    if generated?.dispatchesRepeat != true, generated?.keyboardPairDigest == nil { generated = nil }
    generated?.claimsSharedPrefix = true
    var candidate = menu ?? generated ?? functionLeaves[claim.id] ?? nestedMenus[claim.id]
    if nestedMenus[claim.id] != nil, requireMarker, !hasTimedOwner(scoped[bundle]) {
      candidate = nil
    }
    if candidate?.menuHoldDuration != nil {
      if incoming.contains(bundle) || context.timedMenus[bundle] == nil { candidate = nil }
    } else if candidate?.allowedBundles.allSatisfy({ !incoming.contains($0) && scoped[$0]?.count == 1 }) != true {
      candidate = nil
    }
    if context.buttonScopes.contains(bundle), let button = scopedButtons[claim.id] { candidate = button }
    if let tap = scopedTap(claim, bundle: bundle, path: path, context: context) {
      candidate = tap
      candidate?.claimsSharedPrefix = true
    }
    let reviewed = candidate != nil && (!requireMarker || claim.marker == candidate)
    if reviewed { result[claim.id] = candidate }
    addSharedRule(.init(
      workflowID: claim.id,
      signature: context.root,
      allowedBundleIdentifiers: [bundle],
      continuation: Array(path.dropFirst()),
      allowRepeat: false,
      holdDuration: (context.timedMenus[bundle] ?? candidate?.prefixHoldMilliseconds).map { .milliseconds($0) },
      isAvailable: hide || reviewed,
      requiresOwnedPrefix: nestedMenus[claim.id] != nil,
    ))
  }

  private func hasTimedOwner(_ peers: [Claim]?) -> Bool {
    peers?.contains { $0.marker?.menuHoldDuration != nil && $0.marker == functionLeaves[$0.id] } == true
  }

  private func scopedTap(
    _ claim: Claim, bundle: String, path: [KeyboardTriggers.Signature], context: FunctionFamilyContext,
  ) -> ImportedKeyboardRoute? {
    guard let tap = sharedPlayback[claim.id], tap.playbackHoldDuration != nil, let peers = context.scoped[bundle],
          !context.incoming.contains(bundle), peers.last?.plainPrefix == true,
          peers.allSatisfy({ $0.eligibleScope && !$0.preferred && $0.path?.count == 2 &&
              ($0.id == claim.id || ($0.plainPrefix && $0.path != path)) }) else { return nil }

    return tap
  }
}
