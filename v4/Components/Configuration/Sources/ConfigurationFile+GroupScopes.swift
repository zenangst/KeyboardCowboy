import Foundation

extension ConfigurationFile {
  public struct RouteID: Hashable, Sendable {
    let workflow: String
    let bundle: String?
  }

  var groupScopes: [String: GroupApplicationRule] {
    var result: [String: GroupApplicationRule] = [:]
    for group in configurations.flatMap(\.groups) where group.isEnabled && group.hasApplicationScope {
      guard let rule = group.applicationRule, rule.isValid else { continue }

      for workflow in group.workflows { result[workflow.id] = rule }
    }
    return result
  }
}

extension ConfigurationFile.GroupApplicationRule {
  func permits(_ bundle: String) -> Bool {
    switch self {
    case .all: true
    case let .allow(ids): ids.contains(bundle)
    case let .disallow(ids): !ids.contains(bundle)
    }
  }

  func scopes(for bundle: String?) -> [String?] {
    if let bundle { return permits(bundle) ? [bundle] : [] }
    if case let .allow(ids) = self { return ids }
    return [nil]
  }

  var exclusions: Set<String> {
    if case let .disallow(ids) = self { return Set(ids) }
    return []
  }
}

extension ConfigurationFile.KeyboardActivation {
  public var routeID: ConfigurationFile.RouteID { .init(workflow: workflowID, bundle: chord.bundleIdentifier) }

  func scoped(to rule: ConfigurationFile.GroupApplicationRule) -> [Self] {
    rule.scopes(for: chord.bundleIdentifier).map { bundle in
      if bundle == chord.bundleIdentifier {
        var route = self
        if bundle == nil { route.excludedBundleIdentifiers = rule.exclusions }
        return route
      }
      let scoped = ConfigurationDocument.Workflow.KeyboardActivation(
        keyCode: chord.keyCode, modifiers: chord.modifiers, bundleIdentifier: bundle,
        modeID: chord.modeID, consumesInput: chord.consumesInput,
      )
      return Self(workflowID: workflowID, workflowName: workflowName, chord: scoped, peek: peek)
    }
  }
}

extension ConfigurationFile.KeyboardSequenceActivation {
  public var routeID: ConfigurationFile.RouteID { .init(workflow: workflowID, bundle: sequence.bundleIdentifier) }

  func scoped(to rule: ConfigurationFile.GroupApplicationRule) -> [Self] {
    rule.scopes(for: sequence.bundleIdentifier).map { bundle in
      let scoped = ConfigurationDocument.Workflow.KeyboardSequenceActivation(
        chords: sequence.chords, bundleIdentifier: bundle, leaderKey: sequence.leaderKey,
        heldLeader: sequence.heldLeader, minimumHoldMilliseconds: sequence.minimumHoldMilliseconds,
        allowRepeat: sequence.allowRepeat,
      )
      return Self(
        workflowID: workflowID, sequence: scoped, excludedBundleIdentifiers: bundle == nil ? rule.exclusions : [],
      )
    }
  }
}
