public extension KeyboardTriggers {
  struct Matcher: Sendable {
    private let rulesBySignature: [Signature: [Rule]]
    private let rootsWithUnavailableContinuations: Set<Signature>

    public init(rules: [Rule]) {
      let enabled = rules.filter { $0.isGroupEnabled && $0.isWorkflowEnabled }
      rulesBySignature = Dictionary(grouping: enabled, by: \.signature)
      rootsWithUnavailableContinuations = Set(
        enabled.lazy
          .filter { (!$0.isAvailable || $0.requiresOwnedPrefix) && !$0.isSingleKey }
          .map(\.signature),
      )
    }

    /// App-specific bindings precede global bindings; within each scope, active mode order
    /// precedes modeless bindings. The last eligible rule wins a tie.
    public func match(
      _ signature: Signature,
      frontmostBundleIdentifier: String?,
      enabledModeIDs: [String] = [],
    ) -> String? {
      guard let rules = rulesBySignature[signature] else { return nil }

      let rule = Self.winner(
        in: rules,
        frontmostBundleIdentifier: frontmostBundleIdentifier,
        enabledModeIDs: enabledModeIDs,
        accepting: \.isSingleKey,
      )
      return rule?.isAvailable == true ? rule?.workflowID : nil
    }

    /// Structural reachability for review, without simulating key timing or executing a destination.
    public func canReach(_ workflowID: String, path: [Signature], frontmostBundleIdentifier: String?) -> Bool {
      var prefix: [Signature] = []
      for key in path {
        prefix.append(key)
        let decision = matchSequence(
          prefix,
          frontmostBundleIdentifier: frontmostBundleIdentifier,
          enabledModeIDs: [],
          ownsPrefix: prefix.count > 1,
        ).decision
        if prefix.count == path.count { return decision.match == .exact(workflowID) }
        guard decision.match == .partial, decision.disposition == .suppress else { return false }
      }
      return false
    }

    func matchSequence(
      _ signatures: [Signature], frontmostBundleIdentifier: String?, enabledModeIDs: [String], ownsPrefix: Bool = false,
      canRunWorkflow: ((String) -> Bool)? = nil,
    ) -> (decision: Decision, rule: Rule?) {
      guard let first = signatures.first, let rules = rulesBySignature[first] else { return (.noMatch, nil) }

      let path = Path(suffix: signatures.dropFirst(), ownsPrefix: ownsPrefix, canRunWorkflow: canRunWorkflow)
      let checksAvailability = rootsWithUnavailableContinuations.contains(first) || canRunWorkflow != nil
      guard var rule = Self.winner(
        in: rules,
        frontmostBundleIdentifier: frontmostBundleIdentifier,
        enabledModeIDs: enabledModeIDs,
        isFallback: path.usesWildcard,
        isPartial: path.isPartial,
        accepting: path.matchesPath,
      )
      else { return (.noMatch, nil) }

      let blocked: Decision = ownsPrefix ? Decision(match: .unavailable, disposition: .suppress) : .noMatch
      if checksAvailability, path.isPartial(rule) {
        let reachable = path.reachableSibling(
          of: rule, in: rules, frontmostBundleIdentifier: frontmostBundleIdentifier, enabledModeIDs: enabledModeIDs,
        )
        guard let reachable else {
          // Inside an owned path the next key may still distinguish a saved leaf from a miss.
          return ownsPrefix ? (Decision(match: .partial, disposition: .suppress, consumesPrefix: true), nil) : (
            .noMatch,
            nil,
          )
        }

        // Reachability admits the prefix but must not substitute a sibling's hold duration.
        if !rule.leaderKey, rule.holdDuration == reachable.holdDuration { rule = reachable }
      } else if !path.available(rule) { return (blocked, rule.keepLastPartialMatch ? rule : nil) }

      let shared = path.isPartial(rule) && checksAvailability &&
        Self.winner(
          in: rules,
          frontmostBundleIdentifier: frontmostBundleIdentifier,
          enabledModeIDs: enabledModeIDs,
          accepting: { !path.available($0) && path.matchesPath($0) },
        ) != nil
      let decision = Decision(
        match: path.isPartial(rule) ? .partial : .exact(rule.workflowID),
        disposition: rule.passthrough ? .passThrough : .suppress,
        consumesPrefix: shared || rule.retainWhileModifierHeld,
      )
      return (decision, rule)
    }

    private struct Path {
      let suffix: ArraySlice<Signature>
      let ownsPrefix: Bool
      let canRunWorkflow: ((String) -> Bool)?

      func usesWildcard(_ rule: Rule) -> Bool {
        rule.endsWithAnyKey && suffix.count == rule.continuation.count + 1
      }

      func isPartial(_ rule: Rule) -> Bool {
        suffix.count < rule.continuation.count + (rule.endsWithAnyKey ? 1 : 0)
      }

      func matchesPath(_ rule: Rule) -> Bool {
        usesWildcard(rule) ? rule.continuation.elementsEqual(suffix.dropLast()) : rule.continuation.starts(with: suffix)
      }

      func available(_ rule: Rule) -> Bool {
        rule
          .isAvailable && (!rule.requiresOwnedPrefix || (ownsPrefix && !isPartial(rule))) &&
          (canRunWorkflow?(rule.workflowID) ?? true)
      }

      func reachableSibling(
        of rule: Rule, in rules: [Rule], frontmostBundleIdentifier: String?, enabledModeIDs: [String],
      ) -> Rule? {
        // Only a reachable leaf in the winning scope can own the partial. An unavailable
        // sibling reserves its own continuation, without displacing a usable sibling.
        let scoped = frontmostBundleIdentifier.map(rule.allowedBundleIdentifiers.contains) == true
        let mode = enabledModeIDs.first(where: rule.modeIDs.contains)
        return Matcher.winner(
          in: rules,
          frontmostBundleIdentifier: frontmostBundleIdentifier,
          enabledModeIDs: enabledModeIDs,
          isPartial: isPartial,
        ) { candidate in
          guard matchesPath(candidate), isPartial(candidate), available(candidate),
                (frontmostBundleIdentifier.map(candidate.allowedBundleIdentifiers.contains) == true) == scoped,
                enabledModeIDs.first(where: candidate.modeIDs.contains) == mode else { return false }

          let leaf = Matcher.winner(
            in: rules,
            frontmostBundleIdentifier: frontmostBundleIdentifier,
            enabledModeIDs: enabledModeIDs,
          ) {
            $0.continuation == candidate.continuation && $0.endsWithAnyKey == candidate.endsWithAnyKey
          }
          return leaf.map(available) == true
        }
      }
    }

    private static func winner(
      in rules: [Rule], frontmostBundleIdentifier: String?, enabledModeIDs: [String],
      isFallback: (Rule) -> Bool = { _ in false },
      isPartial: (Rule) -> Bool = { _ in false },
      accepting: (Rule) -> Bool,
    ) -> Rule? {
      func shouldReplace(_ current: Rule?, with candidate: Rule) -> Bool {
        guard let current else { return true }

        if isFallback(current) != isFallback(candidate) { return !isFallback(candidate) }
        // v3's cache keeps an existing leader partial against later partials,
        // but a later exact binding can still replace it.
        return !(current.leaderKey && isPartial(current) && isPartial(candidate))
      }

      var firstGlobal: Rule?
      func matchMode(_ modeID: String?) -> Rule? {
        var global: Rule?
        var scoped: Rule?
        for rule in rules {
          guard modeID.map(rule.modeIDs.contains) ?? rule.modeIDs.isEmpty, accepting(rule) else { continue }

          if let app = frontmostBundleIdentifier {
            guard !rule.disallowedBundleIdentifiers.contains(app) else { continue }

            if app != Rule.globalBundleIdentifier, rule.allowedBundleIdentifiers.contains(app) {
              if shouldReplace(scoped, with: rule) { scoped = rule }
              continue
            }
          }

          let bundles = rule.allowedBundleIdentifiers
          let isGlobal = bundles.isEmpty || bundles.contains(Rule.globalBundleIdentifier)
          if isGlobal, shouldReplace(global, with: rule) {
            global = rule
          }
        }
        if firstGlobal == nil { firstGlobal = global }
        return scoped
      }

      for modeID in enabledModeIDs {
        if let match = matchMode(modeID) { return match }
      }
      return matchMode(nil) ?? firstGlobal
    }
  }
}
