extension KeyboardTriggers {
  /// Offline only. One instance per configuration, layout and authorization generation.
  struct LastChordSimulation {
    let matcher: Matcher
    let repeatWorkflowIDs: Set<String>
    private(set) var path: [Signature] = []

    mutating func record(_ match: SequenceMatch, path: [Signature], app: String, modes: [String] = []) {
      guard case let .exact(id) = match, !repeatWorkflowIDs.contains(id) else { return }

      // An unsupported completed match must not expose an older chord.
      self.path = winner(path, app: app, modes: modes, approved: { _ in true }) == id ? path : []
    }

    func resolve(app: String, modes: [String] = [], approved: @escaping (String) -> Bool) -> String? {
      winner(path, app: app, modes: modes, approved: approved)
    }

    private func winner(
      _ path: [Signature],
      app: String,
      modes: [String],
      approved: @escaping (String) -> Bool,
    ) -> String? {
      guard !app.isEmpty, app != "*", (1 ... 32).contains(path.count) else { return nil }

      var prefix: [Signature] = []
      for key in path {
        prefix.append(key)
        let (decision, rule) = matcher.matchSequence(
          prefix, frontmostBundleIdentifier: app, enabledModeIDs: modes, ownsPrefix: prefix.count > 1,
          canRunWorkflow: { !repeatWorkflowIDs.contains($0) && approved($0) },
        )
        guard decision.disposition == .suppress, let rule, rule.holdDuration == nil, rule.releaseAfter == nil,
              !rule.endsWithAnyKey, !rule.leaderKey, !rule.retainWhileModifierHeld else { return nil }

        if prefix.count == path.count {
          guard case let .exact(id) = decision.match else { return nil }

          return id
        }
        guard decision.match == .partial else { return nil }
      }
      return nil
    }
  }
}
