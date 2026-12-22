import Commands
import Foundation

public extension ConfigurationFile {
  internal static func isValidKeyboardSequence(
    _ sequence: ConfigurationDocument.Workflow
      .KeyboardSequenceActivation,
  ) -> Bool {
    hasSupportedSequenceLength(sequence) && hasSupportedSequencePrefix(sequence)
      && hasValidHeldLeader(sequence) && hasValidSequenceTiming(sequence)
      && hasValidSequenceChords(sequence) && hasValidSequenceScope(sequence)
  }

  internal static func hasSupportedSequenceLength(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> Bool {
    ConfigurationDocument.Workflow.KeyboardSequenceActivation.supportedLengths.contains(sequence.chords.count)
  }

  internal static func hasSupportedSequencePrefix(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> Bool {
    sequence.heldLeader == true || sequence.chords.first?.modifiers.contains(where: { $0 != .shift }) == true
  }

  internal static func hasValidHeldLeader(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> Bool {
    sequence.heldLeader != true ||
      (sequence.chords.count == 2 && sequence.chords[0].keyCode != sequence.chords[1].keyCode
        && sequence.leaderKey != true)
  }

  internal static func hasValidSequenceTiming(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> Bool {
    (sequence.minimumHoldMilliseconds.map { sequence.heldLeader == true && (0 ... 60000).contains($0) } ?? true)
      && (sequence.allowRepeat != true || sequence.heldLeader == true)
  }

  internal static func hasValidSequenceChords(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> Bool {
    sequence.chords.allSatisfy { $0.keyCode < 128 && Set($0.modifiers).count == $0.modifiers.count }
  }

  internal static func hasValidSequenceScope(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) -> Bool {
    (sequence.leaderKey != true || sequence.bundleIdentifier != nil)
      && (sequence.bundleIdentifier.map(isExactBundleID) ?? true)
  }

  /// Resolve sequences without replacing existing shorter activation claims.
  func keyboardSequenceActivations() -> [KeyboardSequenceActivation] {
    let (candidates, blocked) = sequenceCandidates()
    let compatible = compatibleSequences(candidates)
    let resolved = resolvedSequences(compatible)
    let reachable = reachableSequences(resolved)
    let routesByID = Dictionary(uniqueKeysWithValues: reachable.map { ($0.routeID, $0) })
    return resolved.compactMap { blocked.contains($0.workflowID) ? nil : routesByID[$0.routeID] }
  }

  private func sequenceCandidates() -> ([KeyboardSequenceActivation], Set<String>) {
    let chords = keyboardCandidates()
    let scopes = groupScopes
    var candidates: [KeyboardSequenceActivation] = []
    var blocked: Set<String> = []
    let held = heldWorkflowsInImportedConfigurations.filter { $0.keyboardSequenceActivation?.heldLeader == true }
    for workflow in explicitActivationWorkflows + held {
      guard workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
            let sequence = workflow.keyboardSequenceActivation, Self.isValidKeyboardSequence(sequence),
            let first = sequence.chords.first,
            !importedKeyboardRootIsReserved(.init(
              code: first.keyCode, modifiers: first.modifiers, bundle: sequence.bundleIdentifier, acceptsFnAlias: false,
            )) else { continue }

      if workflow.commands.contains(where: \.hasConflictingIdentity) {
        blocked.insert(workflow.id)
      } else {
        let supported = sequence.heldLeader == true ? workflow.supportsSequenceActivation :
          workflow.executionSupport.supportsKeyboardActivation
        guard supported else { continue }
      }
      let candidate = KeyboardSequenceActivation(workflowID: workflow.id, sequence: sequence)
      for route in candidate.scoped(to: scopes[workflow.id] ?? .all) {
        guard !chords.contains(where: {
          sequenceConflicts(route.sequence, first: first, route: $0)
        }) else { continue }

        candidates.append(route)
      }
    }
    return (candidates, blocked)
  }

  private func sequenceConflicts(
    _ sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
    first: ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord,
    route: KeyboardActivation,
  ) -> Bool {
    let otherScope = route.chord.bundleIdentifier
    let modifiers = Set(route.chord.modifiers)
    let prefix = Set(first.modifiers)
    let sequenceModifiers = route.peek != nil || modifiers.contains(.function)
      ? prefix
      : prefix.subtracting([.function])
    return route.chord.keyCode == first.keyCode && modifiers == sequenceModifiers
      && (sequence.bundleIdentifier == nil || otherScope == nil || sequence.bundleIdentifier == otherScope)
  }

  private func compatibleSequences(_ candidates: [KeyboardSequenceActivation]) -> [KeyboardSequenceActivation] {
    candidates.filter { candidate in
      guard candidate.sequence.consumesInput else { return true }

      let scope = candidate.sequence.bundleIdentifier
      return !candidates.contains { other in
        (!other.sequence.consumesInput
          || (other.sequence.heldLeader == true) != (candidate.sequence.heldLeader == true))
          && (scope == nil || other.sequence.bundleIdentifier == nil || other.sequence.bundleIdentifier == scope)
          && other.signature.first == candidate.signature.first
      }
    }
  }

  private func resolvedSequences(_ compatible: [KeyboardSequenceActivation]) -> [KeyboardSequenceActivation] {
    let claims = compatible.reduce(into: [[KeyboardSequenceActivation.ChordSignature]: [String?: Int]]()) {
      $0[$1.signature, default: [:]][$1.sequence.bundleIdentifier, default: 0] += 1
    }
    return compatible.compactMap { candidate in
      let scope = candidate.sequence.bundleIdentifier
      guard let scopes = claims[candidate.signature], scopes[scope] == 1,
            workflowIDCounts[candidate.workflowID] == 1 else { return nil }

      var route = candidate
      if scope == nil { route.excludedBundleIdentifiers.formUnion(scopes.keys.compactMap(\.self)) }
      return route
    }
  }

  private func reachableSequences(_ resolved: [KeyboardSequenceActivation]) -> [KeyboardSequenceActivation] {
    var reachable: [KeyboardSequenceActivation] = []
    for var route in resolved.sorted(by: { $0.sequence.chords.count < $1.sequence.chords.count }) {
      let signature = route.signature
      let prefixes = reachable.filter { shorter in
        shorter.signature.count < signature.count && signature.starts(with: shorter.signature)
      }
      if let scope = route.sequence.bundleIdentifier {
        guard !prefixes.contains(where: {
          $0.sequence.bundleIdentifier == scope
            || ($0.sequence.bundleIdentifier == nil && !$0.excludedBundleIdentifiers.contains(scope))
        }) else { continue }
      } else {
        guard !prefixes.contains(where: { $0.sequence.bundleIdentifier == nil }) else { continue }

        route.excludedBundleIdentifiers.formUnion(prefixes.compactMap(\.sequence.bundleIdentifier))
      }
      reachable.append(route)
    }
    return reachable
  }

  internal var explicitActivationWorkflows: [ConfigurationDocument.Workflow] {
    let groups = configurations.filter { $0.userModes == nil }.flatMap(\.groups)
    return groups.filter { $0.isEnabled && $0.userModes == nil && $0.applicationRule?.isValid == true }
      .flatMap(\.workflows)
      .filter { $0.isEnabled && !$0.id.isEmpty }
  }

  internal var explicitKeyboardWorkflows: [ConfigurationDocument.Workflow] {
    explicitActivationWorkflows.filter(\.supportsSequenceActivation)
  }

  internal var heldWorkflowsInImportedConfigurations: [ConfigurationDocument.Workflow] {
    configurations.filter { $0.userModes != nil && $0.legacyFields == nil }
      .flatMap(\.groups)
      .filter { $0.isEnabled && $0.rule == nil && $0.userModes == nil && $0.legacyFields == nil }
      .flatMap(\.workflows)
      .filter { $0.isEnabled && !$0.id.isEmpty && $0.supportsSequenceActivation }
  }

  internal var importedKeyboardShortcutWorkflows: [ConfigurationDocument.Workflow] {
    // shortcut: Only a single v3 import with no group rules or memberships is supported until their semantics
    // are implemented.
    guard configurations.count == 1, let configuration = configurations.first,
          configuration.userModes != nil else { return [] }

    return configuration.groups
      .filter { $0.isEnabled && $0.rule == nil && $0.userModes == nil }
      .flatMap(\.workflows)
      .filter { workflow in
        workflow.isEnabled && !workflow.id.isEmpty
          && workflow.keyboardModeActivation == nil && workflow.keyboardSequenceActivation == nil
          && (workflow.keyboardActivation.map {
            $0.isImportedWorkflowShortcut == true && $0.bundleIdentifier == nil && $0.modeID == nil && $0
              .consumesInput != true
          } ?? true)
          && workflow.commands.contains { $0.legacyPayload != nil }
          && workflow.executionSupport.supportsKeyboardActivation
      }
  }

  internal static func isValidKeyboardChord(
    keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) -> Bool {
    keyCode < 128 && modifiers.contains(where: { $0 != .shift }) && Set(modifiers).count == modifiers.count
  }

  internal func keyboardCandidates() -> [KeyboardActivation] {
    let native = explicitActivationWorkflows.filter { $0.keyboardActivation?.isImportedWorkflowShortcut != true }
    let imported = importedKeyboardShortcutWorkflows
      .filter { $0.keyboardActivation?.isImportedWorkflowShortcut == true }
    let scopes = groupScopes
    let candidates: [KeyboardActivation] = (native + imported).compactMap { workflow in
      guard workflow.keyboardSequenceActivation == nil,
            workflow.keyboardActivation == nil || workflow.keyboardModeActivation == nil,
            let chord = workflow.keyboardActivation ?? workflow.keyboardModeActivation,
            (chord.modeID != nil) == (workflow.keyboardModeActivation != nil),
            Self.isValidKeyboardChord(keyCode: chord.keyCode, modifiers: chord.modifiers),
            chord.bundleIdentifier.map(Self.isExactBundleID) ?? true,
            chord.modeID.map(Self.isModeID) ?? true else { return nil }

      let peek = workflow.keyboardActivation?.consumesInput == true ? workflow.keyboardPeek : nil
      guard !importedKeyboardRootIsReserved(.init(
              code: chord.keyCode,
              modifiers: chord.modifiers,
              bundle: chord.bundleIdentifier,
              acceptsFnAlias: peek == nil,
            )),
            peek != nil || workflow.supportsExplicitChord(allowsRepeatLast: workflow.keyboardActivation != nil) ||
            workflow.commands.contains(where: \.hasConflictingIdentity) else { return nil }

      return .init(workflowID: workflow.id, workflowName: workflow.name, chord: chord, peek: peek)
    }
    return reviewedOriginalBindings + candidates.flatMap { $0.scoped(to: scopes[$0.workflowID] ?? .all) }
  }

  internal func resolveKeyboardActivations(
    _ candidates: [KeyboardActivation], activeModeID: String?, preview: Bool = false,
  ) -> [KeyboardActivation] {
    let counts = workflowIDCounts
    let blocked = Set(
      explicitActivationWorkflows.lazy
        .filter { $0.commands.contains(where: \.hasConflictingIdentity) }
        .map(\.id),
    )
    let scopeCounts = candidates.reduce(into: [KeyboardActivation.Layer: [String?: Int]]()) {
      $0[$1.layer, default: [:]][$1.chord.bundleIdentifier, default: 0] += 1
    }
    return candidates.compactMap { candidate in
      let scope = candidate.chord.bundleIdentifier
      let modeID = candidate.chord.modeID
      guard preview || modeID == nil || modeID == activeModeID,
            let scopes = scopeCounts[candidate.layer], scopes[scope] == 1,
            counts[candidate.workflowID] == 1, !blocked.contains(candidate.workflowID) else { return nil }

      var route = candidate
      var exclusions = scope == nil ? Set(scopes.keys.compactMap(\.self)) : []
      let claims = activeModeID.flatMap { scopeCounts[.init(signature: candidate.signature, modeID: $0)] }
      if !preview, modeID == nil, let claims {
        // Claims override ordinary bindings even when a conflict prevents a mode route.
        guard claims[nil] == nil, scope.map({ claims[$0] == nil }) ?? true else { return nil }

        if scope == nil { exclusions.formUnion(claims.keys.compactMap(\.self)) }
      }
      if scope == nil {
        // A conflicting app-specific claim must not fall back to the global workflow.
        route.excludedBundleIdentifiers.formUnion(exclusions)
      }
      return route
    }
  }

  internal func changedKeyboardRoutes(
    in edited: Self, editing workflowID: String, from original: ConfigurationDocument.Workflow.KeyboardActivation?,
    to chord: ConfigurationDocument.Workflow.KeyboardActivation,
  ) -> Set<String> {
    let beforeCandidates = keyboardCandidates()
    let afterCandidates = edited.keyboardCandidates()
    let modes: [String?] = [nil] + Set(beforeCandidates.compactMap(\.chord.modeID)).map(Optional.some)
    let fnSignatures = Set([original, chord].compactMap { activation -> KeyboardActivation.Signature? in
      activation.map { .init(keyCode: $0.keyCode, modifiers: Set($0.modifiers).union([.function])) }
    })
    for mode in modes {
      let before = resolveKeyboardActivations(beforeCandidates, activeModeID: mode)
      let after = edited.resolveKeyboardActivations(afterCandidates, activeModeID: mode)
      let otherBefore = before.filter { $0.workflowID != workflowID }
      let otherAfter = after.filter { $0.workflowID != workflowID }
      guard otherBefore.elementsEqual(otherAfter, by: {
        $0.routeID == $1.routeID && $0.excludedBundleIdentifiers == $1.excludedBundleIdentifiers
      }) else {
        return Self.changedCoverage(otherBefore, otherAfter, id: \.routeID, exclusions: \.excludedBundleIdentifiers)
      }

      // The Service also installs Fn aliases for non-Peek chords, with exact app scope taking priority.
      let scopes: [String?] = [nil] + Set((before + after).compactMap(\.chord.bundleIdentifier)).map(Optional.some)
      for signature in fnSignatures {
        for scope in scopes {
          let old = Self.fnRoute(signature, in: scope, routes: before)
          let new = Self.fnRoute(signature, in: scope, routes: after)
          if (old == workflowID ? nil : old) != (new == workflowID ? nil : new) {
            return Set([old, new].compactMap { $0 }).subtracting([workflowID])
          }
        }
      }
    }
    return Self.changedCoverage(
      keyboardSequenceActivations(), edited.keyboardSequenceActivations(),
      id: \.routeID, exclusions: \.excludedBundleIdentifiers,
    )
  }

  private static func changedCoverage<Route>(
    _ before: [Route], _ after: [Route], id: KeyPath<Route, RouteID>, exclusions: KeyPath<Route, Set<String>>,
  ) -> Set<String> {
    let previous = Dictionary(uniqueKeysWithValues: before.map { ($0[keyPath: id], $0[keyPath: exclusions]) })
    let current = Dictionary(uniqueKeysWithValues: after.map { ($0[keyPath: id], $0[keyPath: exclusions]) })
    let changed = Set(previous.keys).union(current.keys).filter { previous[$0] != current[$0] }
    return Set(changed.map(\.workflow))
  }

  internal static func sameKeyboardSequenceCoverage(
    _ before: [KeyboardSequenceActivation],
    _ after: [KeyboardSequenceActivation],
  ) -> Bool {
    before.elementsEqual(after, by: {
      $0.routeID == $1.routeID && $0.excludedBundleIdentifiers == $1.excludedBundleIdentifiers
    })
  }

  private static func fnRoute(
    _ signature: KeyboardActivation.Signature, in scope: String?, routes: [KeyboardActivation],
  ) -> String? {
    let matching = routes.filter { route in
      (route.chord.bundleIdentifier == nil || route.chord.bundleIdentifier == scope)
        && (scope.map { !route.excludedBundleIdentifiers.contains($0) } ?? true)
        && route.chord.keyCode == signature.keyCode
        && (route.signature == signature
          || (route.peek == nil && route.signature.modifiers.union([.function]) == signature.modifiers))
    }
    let scoped = matching.filter { $0.chord.bundleIdentifier == scope }
    let eligible = scoped.isEmpty ? matching : scoped
    return (eligible.last { $0.signature == signature } ?? eligible.last)?.workflowID
  }

  /// Find the one eligible explicit rule. The caller must also enforce approval.
  func applicationActivation(excluding serviceID: String = Self.serviceBundleIdentifier) -> ApplicationActivation? {
    let scopes = groupScopes
    var candidates: [ApplicationActivation] = explicitActivationWorkflows.compactMap { workflow in
      guard let bundleID = workflow.applicationActivationBundleID, bundleID != serviceID,
            Self.isExactBundleID(bundleID), scopes[workflow.id]?.permits(bundleID) != false,
            workflow.executionSupport.supportsApplicationActivation else { return nil }

      return .init(workflowID: workflow.id, bundleIdentifier: bundleID, contexts: ["frontMost"], companion: nil)
    }
    // A mode definition does not scope a group that has no mode rule.
    if configurations.count == 1, let configuration = configurations.first, configuration.legacyFields == nil {
      for group in configuration.groups {
        guard group.isEnabled, group.rule == nil, group.userModes == nil, group.legacyFields == nil else { continue }

        for workflow in group.workflows where workflow.isEnabled && !workflow.id.isEmpty {
          guard !workflow.commands.contains(where: \.hasConflictingIdentity),
                let activation = workflow.applicationCompanionActivation, workflow.applicationActivationBundleID == nil,
                activation.bundleIdentifier != serviceID, Self.isExactBundleID(activation.bundleIdentifier),
                !activation.contexts.isEmpty, Set(activation.contexts).count == activation.contexts.count,
                let companion = workflow.applicationCompanionCommand, companion == activation.command,
                companion.application.bundleIdentifier != serviceID,
                companion.application.bundleIdentifier != activation.bundleIdentifier else { continue }

          candidates.append(.init(
            workflowID: workflow.id, bundleIdentifier: activation.bundleIdentifier,
            contexts: Set(activation.contexts.map(\.rawValue)), companion: companion,
          ))
        }
      }
    }
    guard candidates.count == 1, let rule = candidates.first,
          workflowIDCounts[rule.workflowID] == 1 else { return nil }

    return rule
  }

  internal var workflowIDCounts: [String: Int] {
    configurations.flatMap(\.groups).flatMap(\.workflows).reduce(into: [:]) { $0[$1.id, default: 0] += 1 }
  }

  private static func isModeID(_ id: String) -> Bool {
    let alphanumeric = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    let allowed = CharacterSet(charactersIn: alphanumeric + "._-")
    return id.utf8.count <= 64 && id.first.map(alphanumeric.contains) == true
      && id.unicodeScalars.allSatisfy(allowed.contains)
  }

  internal static func isExactBundleID(_ id: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
    return id.contains(".") && id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
      !part.isEmpty && part.unicodeScalars.allSatisfy(allowed.contains)
    }
  }
}
