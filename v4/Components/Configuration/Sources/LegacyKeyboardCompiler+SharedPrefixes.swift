import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  private struct SharedPrefixContext {
    let root: KeyboardTriggers.Signature
    let family: [Claim]
    let globals: [Claim]
    let incoming: Set<String?>
    let scopes: [String?: [Claim]]
    let exactSingleScopes: Bool
    let ordinaryFamily: Bool
    let ownsFunctionRoot: Bool
    let buttonFamily: Bool
    let hasText: Bool
    let hasPair: Bool
  }

  private struct SharedWinnerContext {
    let winner: Claim
    let winners: [Claim]
    let peers: [Claim]
    let path: [KeyboardTriggers.Signature]
  }

  @inline(never) func resolveSharedPrefixes(_ context: Family, buttonScopes: Set<String>, handlesFunctionFamily: Bool) {
    guard !handlesFunctionFamily else { return }

    let root = context.root
    let family = context.claims
    let globals = context.globals
    let incoming = context.incoming
    // The last saved partial in each scope determines the root's behavior.
    // Unavailable terminals still reserve their exact path after a reviewed leaf arms it.
    let exactSingleScopes = family.allSatisfy(\.eligibleScope)
    let hasNewWindow = family.contains { $0.sharedDestinationSequence?.newWindowTiling != nil }
    let hasText = family.contains { $0.sharedDestinationSequence?.textDigest != nil }
    let hasPair = family.contains { $0.sharedDestinationSequence?.keyboardPairDigest != nil }
    let ordinaryFamily =
      (exactSingleScopes || ((hasNewWindow || hasText) && family.allSatisfy(\.hasExactScope))) &&
      (continuationScopes[root] == nil || hasNewWindow)
    let playbackFamily = family.contains { sharedPlayback[$0.id] != nil } && family.allSatisfy(\.hasExactScope)
    // Global Fn pairs can own an untimed root only outside every scoped family and incoming path.
    let globalPairs = globals.compactMap { globalFunctionPairs[$0.id] }
    let ownsFunctionRoot = !incoming.contains(nil) && family.allSatisfy(\.hasExactScope) &&
      globals.allSatisfy { $0.eligibleScope && $0.plainPrefix } && Set(globals.compactMap(\.path))
      .count == globals.count &&
      globalPairs.contains { $0.sharedMenuLeaf == true } && globalPairs
      .contains { $0.guardedSharedPlayback == true }
    // Duplicate global web claims do not decide ownership inside an exact app scope.
    let buttonFamily = !buttonScopes.isEmpty && globals.allSatisfy {
      $0.eligibleScope && $0.unconditional && $0.plainPrefix && $0.globalOpenSequence != nil && $0.path == globals
        .first?.path
    }
    let scopes = Dictionary(grouping: family, by: \.bundle)
    let sharedContext = SharedPrefixContext(
      root: root,
      family: family,
      globals: globals,
      incoming: incoming,
      scopes: scopes,
      exactSingleScopes: exactSingleScopes,
      ordinaryFamily: ordinaryFamily,
      ownsFunctionRoot: ownsFunctionRoot,
      buttonFamily: buttonFamily,
      hasText: hasText,
      hasPair: hasPair,
    )
    let handled = resolveSharedPrefixFamilies(sharedContext, playbackFamily: playbackFamily, buttonScopes: buttonScopes)
    if buttonFamily, !handled {
      resolveUnmatchedButtonFamily(sharedContext, buttonScopes: buttonScopes)
    }
  }

  private func resolveSharedPrefixFamilies(
    _ context: SharedPrefixContext,
    playbackFamily: Bool,
    buttonScopes: Set<String>,
  ) -> Bool {
    guard !heldOnly, context.family.count > 1 || context.hasText || context.hasPair,
          !(context.globals.count == 1 && context.globals.first?.globalOpenSequence != nil),
          context.ordinaryFamily || playbackFamily || context.ownsFunctionRoot,
          context.family.allSatisfy({
            $0.unconditional && !$0.preferred &&
              ($0.path?.count == 2 || (context.globals.isEmpty && $0.path?.count == 3))
          }),
          workspaceRootFlags[context.root.keyCode] == nil, wildcardContinuationScopes.isEmpty,
          context.scopes.values.allSatisfy({ validSharedPeers($0, hasText: context.hasText) }) else { return false }

    let pathsByScope = context.scopes.mapValues { Dictionary(grouping: $0, by: \.path) }
    var seen: [String?: Set<[KeyboardTriggers.Signature]>] = [:]
    // Pick each last exact claim, then emit the winners in saved order for partial precedence.
    let winners = context.family.reversed().filter { claim in
      guard let path = claim.path else { return false }

      return seen[claim.bundle, default: []].insert(path).inserted
    }
    for winner in winners.reversed() {
      guard let path = winner.path, let peers = context.scopes[winner.bundle],
            let samePath = pathsByScope[winner.bundle]?[path] else { continue }

      resolveSharedWinner(
        SharedWinnerContext(winner: winner, winners: samePath, peers: peers, path: path),
        context: context,
        buttonScopes: buttonScopes,
      )
    }
    return context.buttonFamily
  }

  private func validSharedPeers(_ peers: [Claim], hasText: Bool) -> Bool {
    guard peers.last?.plainPrefix == true ||
      (hasText && peers.allSatisfy { $0.sharedDestinationSequence == nil && $0.menu == nil }) else { return false }

    let paths = peers.compactMap(\.path)
    let triples = paths.filter { $0.count == 3 }
    return triples.isEmpty || (peers.allSatisfy(\.plainPrefix) &&
      !triples.contains { paths.contains(Array($0.prefix(2))) })
  }

  private func resolveSharedWinner(
    _ entry: SharedWinnerContext,
    context: SharedPrefixContext,
    buttonScopes: Set<String>,
  ) {
    let winner = entry.winner
    var route = context.ordinaryFamily ? winner.sharedDestinationSequence ?? winner.menu : nil
    route = validateSharedRoute(
      route,
      winner: winner,
      peers: entry.peers,
      winnerCount: entry.winners.count,
      context: context,
    )
    route = addSharedPlaybackFallback(entry, route: route, context: context)
    route = addSharedFunctionFallback(route, winner: winner, context: context)
    if context.buttonFamily, let bundle = winner.bundle, buttonScopes.contains(bundle),
       let button = scopedButtons[winner.id] { route = button }
    route?.claimsSharedPrefix = true
    let approved = route != nil && (!requireMarker || winner.marker == route)
    if approved { result[winner.id] = route }
    addSharedWinnerRule(winner, path: entry.path, route: route, approved: approved, context: context)
  }

  private func validateSharedRoute(
    _ initial: ImportedKeyboardRoute?,
    winner: Claim,
    peers: [Claim],
    winnerCount: Int,
    context: SharedPrefixContext,
  ) -> ImportedKeyboardRoute? {
    var route = initial
    if route?.keyboardPairDigest != nil, !peers.allSatisfy(\.plainPrefix) { route = nil }
    if !context.exactSingleScopes, route?.newWindowTiling == nil, route?.textDigest == nil,
       !(route?.keyboardPairDigest != nil && winner.bundle != nil && peers.allSatisfy(\.eligibleScope)) { route = nil }
    if route?.generatedKeyboardSequence != nil,
       route?.dispatchesRepeat == true || (route?.newWindowTiling == nil && context.scopes.count != 1) ||
       winner.bundle == nil || !peers.allSatisfy(\.plainPrefix) { route = nil }
    if continuationScopes[context.root] != nil {
      let incoming = incomingWindowPaths[context.root, default: []]
        .filter { $0.bundle == nil || $0.bundle == winner.bundle }
      if route?.newWindowTiling != nil, incoming.count == 1, let path = incoming.first?.path {
        route?.newWindowIncomingPath = path
      } else if route?.newWindowTiling == nil || !incoming.isEmpty { route = nil }
    }
    let globalText = route?.textDigest != nil && winner.bundle == nil && winner.marker?.excludedBundleIdentifiers != nil
    if globalText, !context.incoming.contains(nil), winnerCount == 1, peers.allSatisfy(\.plainPrefix) {
      let excluded = Set(context.family.compactMap(\.bundle)).union(context.incoming.compactMap(\.self))
      route?.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
    }
    return route
  }

  private func addSharedPlaybackFallback(
    _ entry: SharedWinnerContext,
    route: ImportedKeyboardRoute?,
    context: SharedPrefixContext,
  ) -> ImportedKeyboardRoute? {
    let winner = entry.winner
    guard route == nil, var candidate = sharedPlayback[winner.id], entry.winners.count == 1,
          !otherPrefixScopes[context.root, default: []].contains(nil), entry.peers.allSatisfy(\.plainPrefix)
    else {
      return route
    }

    let hasGlobal = context.globals.contains { $0.sharedDestinationSequence?.textDigest != nil || $0.menu != nil }
    if winner.bundle == nil, hasGlobal {
      let excluded = Set(context.family.compactMap(\.bundle))
        .union(otherPrefixScopes[context.root, default: []].compactMap(\.self))
      candidate.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
      return candidate
    }
    guard winner.bundle != nil,
          candidate.allowedBundles.allSatisfy({ bundle in
            guard let siblings = context.scopes[bundle], siblings.allSatisfy(\.plainPrefix),
                  !otherPrefixScopes[context.root, default: []].contains(bundle) else { return false }

            return siblings.filter { $0.path == entry.path }.map(\.id) == [winner.id]
          }) else { return route }

    return candidate
  }

  private func addSharedFunctionFallback(
    _ route: ImportedKeyboardRoute?,
    winner: Claim,
    context: SharedPrefixContext,
  ) -> ImportedKeyboardRoute? {
    guard context.ownsFunctionRoot, winner.bundle == nil, var candidate = globalFunctionPairs[winner.id] else {
      return route
    }

    let excluded = Set(context.family.compactMap(\.bundle)).union(context.incoming.compactMap(\.self))
    if candidate.windowSwitcherDigest != nil {
      guard !requireMarker || context.globals.contains(where: { peer in
        guard var owner = globalFunctionPairs[peer.id], owner.sharedMenuLeaf == true else { return false }

        owner.claimsSharedPrefix = true
        owner.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
        return peer.marker == owner
      }) else { return route }

      return candidate
    }
    candidate.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
    return candidate
  }

  private func addSharedWinnerRule(
    _ winner: Claim,
    path: [KeyboardTriggers.Signature],
    route: ImportedKeyboardRoute?,
    approved: Bool,
    context: SharedPrefixContext,
  ) {
    addSharedRule(.init(
      workflowID: winner.id,
      signature: context.root,
      allowedBundleIdentifiers: winner.bundle.map { [$0] } ?? [],
      disallowedBundleIdentifiers: Set(route?.excludedBundleIdentifiers ?? []),
      continuation: Array(path.dropFirst()),
      allowRepeat: false,
      isAvailable: approved,
      requiresOwnedPrefix: route?.usesPlaybackEdges == true || route?.windowSwitcherDigest != nil,
    ))
    guard let excluded = route?.excludedBundleIdentifiers,
          route?.usesPlaybackEdges == true || route?.textDigest != nil else { return }

    let blocked = excluded.filter { context.scopes[$0]?.contains { $0.path == path } == false }
    if !blocked.isEmpty {
      addSharedRule(.init(
        workflowID: winner.id,
        signature: context.root,
        allowedBundleIdentifiers: Set(blocked),
        continuation: Array(path.dropFirst()),
        allowRepeat: false,
        isAvailable: false,
      ))
    }
  }

  private func resolveUnmatchedButtonFamily(_ context: SharedPrefixContext, buttonScopes: Set<String>) {
    for peer in context.family {
      guard let bundle = peer.bundle, buttonScopes.contains(bundle), let path = peer.path else { continue }

      let button = scopedButtons[peer.id]
      let reviewed = button != nil && (!requireMarker || peer.marker == button)
      if reviewed { result[peer.id] = button }
      addSharedRule(.init(
        workflowID: peer.id,
        signature: context.root,
        allowedBundleIdentifiers: [bundle],
        continuation: Array(path.dropFirst()),
        allowRepeat: false,
        isAvailable: reviewed,
      ))
    }
  }
}
