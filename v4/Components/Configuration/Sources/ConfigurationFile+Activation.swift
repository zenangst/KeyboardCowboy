import Commands
import Foundation

public extension ConfigurationFile {
  static let serviceBundleIdentifier = "com.zenangst.keyboardcowboy.v4"

  struct ActivationReview: Sendable {
    public struct Workflow: Sendable {
      public let id: String
      public let name: String
      public let groupName: String
      public let configurationName: String
      public let importedKeyboardRoute: ImportedKeyboardRoute?
      public let reviewedLayoutConversion: LayoutConversion?
    }

    public let runnableWorkflows: [Workflow]
    public let keyboardOnlyWorkflows: [Workflow]
    public let workflowsRequiringInlineShellApproval: [Workflow]
    public let legacyTriggerWorkflows: [Workflow]
    public let applicationActivation: ApplicationActivation?
    public let keyboardActivations: [KeyboardActivation]
    public let keyboardSequenceActivations: [KeyboardSequenceActivation]
  }

  struct ApplicationActivation: Sendable {
    public let workflowID: String
    public let bundleIdentifier: String
    public let contexts: Set<String>
    public let companion: Command.Application?
  }

  struct KeyboardActivation: Sendable {
    public let workflowID: String
    public let workflowName: String
    public let chord: ConfigurationDocument.Workflow.KeyboardActivation
    public let peek: Command.Application?
    public internal(set) var originalKey: String?
    /// Apps that claim a global chord, including those with conflicting claims.
    public fileprivate(set) var excludedBundleIdentifiers: Set<String> = []

    fileprivate struct Signature: Hashable {
      let keyCode: UInt16
      let modifiers: Set<ConfigurationDocument.Workflow.KeyboardActivation.Modifier>
    }

    fileprivate struct Layer: Hashable {
      let signature: Signature
      let modeID: String?
    }

    fileprivate var signature: Signature {
      .init(keyCode: chord.keyCode, modifiers: Set(chord.modifiers))
    }

    fileprivate var layer: Layer { .init(signature: signature, modeID: chord.modeID) }
  }

  struct KeyboardSequenceActivation: Sendable {
    public let workflowID: String
    public let sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation
    public fileprivate(set) var excludedBundleIdentifiers: Set<String> = []

    fileprivate struct ChordSignature: Hashable {
      let keyCode: UInt16
      let modifiers: Set<ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord.Modifier>
    }

    fileprivate var signature: [ChordSignature] {
      sequence.chords.map { .init(keyCode: $0.keyCode, modifiers: Set($0.modifiers)) }
    }
  }

  enum RunBlocker: Error {
    case pendingReview, notFound, ambiguousID, disabled, unsupported, requiresExternalContext
  }

  func workflowForRun(_ id: String) throws(RunBlocker) -> ConfigurationDocument.Workflow {
    guard !requiresActivationReview else { throw .pendingReview }

    let matches = configurations.flatMap(\.groups).flatMap { group in
      group.workflows.filter { $0.id == id }.map { (group.isEnabled, $0) }
    }
    guard let (groupEnabled, workflow) = matches.first else { throw .notFound }
    guard matches.count == 1 else { throw .ambiguousID }
    guard groupEnabled, workflow.isEnabled else { throw .disabled }
    guard !workflow.commands.contains(where: \.hasConflictingIdentity) else { throw .unsupported }

    return workflow
  }

  /// Validate nested manual runs against this one immutable file. A child can
  /// refer to variables already produced by its parent or an earlier child.
  func executionSupport(for workflow: ConfigurationDocument.Workflow) -> ConfigurationDocument.Workflow
    .ExecutionSupport {
    var variables: Set<String> = []
    return executionSupport(for: workflow, variables: &variables)
  }

  internal func executionSupport(
    for workflow: ConfigurationDocument.Workflow, variables: inout Set<String>,
  ) -> ConfigurationDocument.Workflow.ExecutionSupport {
    guard workflow.commands.contains(where: {
      switch $0.content {
      case .runWorkflow, .legacyUserMode: true
      default: false
      }
    }) else { return workflow.executionSupport(variables: &variables) { _, _ in nil } }

    typealias Workflow = ConfigurationDocument.Workflow
    let entries = configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.map { (workflow: $0, groupEnabled: group.isEnabled, configurationID: configuration.id) }
      }
    }
    let byID = Dictionary(grouping: entries) { $0.workflow.id }
    var modeIDsByConfiguration: [String: Set<String>]?
    var remainingCalls = 256
    func plan(_ current: Workflow, ancestors: Set<String>, variables: inout Set<String>) -> Workflow.ExecutionSupport {
      guard ancestors.count < 16, !ancestors.contains(current.id) else { return .unsupported }

      var modeOwner: (id: String, modeIDs: Set<String>)?
      if current.commands.contains(where: { if case .legacyUserMode = $0.content { true } else { false } }),
         let matches = byID[current.id], matches.count == 1, let configurationID = matches.first?.configurationID {
        if modeIDsByConfiguration == nil { modeIDsByConfiguration = legacyUserModeIDs }
        if let modeIDs = modeIDsByConfiguration?[configurationID] {
          modeOwner = (configurationID, modeIDs)
        }
      }
      let path = ancestors.union([current.id])
      return current.executionSupport(
        variables: &variables, allowsLiteralInlineShell: ancestors.isEmpty, legacyUserModeOwner: modeOwner,
      ) { id, variables in
        guard remainingCalls > 0, let matches = byID[id], matches.count == 1, let target = matches.first,
              target.groupEnabled, target.workflow.isEnabled else { return nil }

        remainingCalls -= 1
        guard case let .steps(steps) = plan(target.workflow, ancestors: path, variables: &variables),
              !steps.contains(where: {
                if case .uiElement = $0 { return true }
                return false
              }) else { return nil }

        return steps
      }
    }
    return plan(workflow, ancestors: [], variables: &variables)
  }

  /// Describe effects the current Service supports after approval, without changing any settings.
  func activationReview() -> ActivationReview {
    var runnable: [ActivationReview.Workflow] = []
    var keyboardOnly: [ActivationReview.Workflow] = []
    var requiresShellApproval: [ActivationReview.Workflow] = []
    var legacy: [ActivationReview.Workflow] = []
    let counts = workflowIDCounts
    let activation = applicationActivation()
    for configuration in configurations {
      for group in configuration.groups {
        for workflow in group.workflows {
          let row = ActivationReview.Workflow(
            id: workflow.id, name: workflow.name, groupName: group.name, configurationName: configuration.name,
            importedKeyboardRoute: workflow.importedKeyboardRoute,
            reviewedLayoutConversion: workflow.reviewedLayoutConversion,
          )
          if group.isEnabled, workflow.isEnabled, !workflow.id.isEmpty, counts[workflow.id] == 1,
             !workflow.commands.contains(where: \.hasConflictingIdentity) {
            let support = executionSupport(for: workflow)
            if workflow.importedKeyboardRoute?.modeLaunch != nil {
              keyboardOnly.append(row)
            }
            else if workflow.importedKeyboardRoute?.desktopFallback != nil || workflow.importedKeyboardRoute?
              .dismissalBridgeDigest != nil || workflow.importedKeyboardRoute?.menuNoticeDigest != nil || workflow
              .importedKeyboardRoute?.focusBridge != nil || workflow.importedKeyboardRoute?
              .spaceBridge != nil || workflow.importedKeyboardRoute?.wrapperOpen?.usesBridge == true {
              keyboardOnly.append(row)
              if !support.literalInlineShellCommandIDsRequiringApproval.isEmpty { requiresShellApproval.append(row) }
            } else if !support.literalInlineShellCommandIDsRequiringApproval.isEmpty {
              requiresShellApproval.append(row)
            }
            else if workflow.importedKeyboardRoute?.sheetHandoff != nil || workflow.importedKeyboardRoute?
              .buttonPredicate != nil || workflow.importedKeyboardRoute?.windowSwitcherDigest != nil || workflow
              .importedKeyboardRoute?.navigationMacro != nil {
              keyboardOnly.append(row)
            } else if support.isRunnable {
              runnable.append(row)
            }
            else if workflow.importedKeyboardRoute?.generatedKeyboardSequence?.meta.notification != nil || workflow
              .importedKeyboardRoute?.modeSwitch != nil || workflow.importedKeyboardRoute?
              .replacementNotification != nil {
              keyboardOnly.append(row)
            }
          }
          let migratedApplicationTrigger = activation.map {
            $0.workflowID == workflow.id
              &&
              (workflow.applicationCompanionActivation != nil || workflow.legacyApplicationTrigger?.bundle == $0
                .bundleIdentifier)
          } ?? false
          if (workflow.trigger != nil && !migratedApplicationTrigger && workflow.importedKeyboardRoute == nil) ||
            workflow.keyboardShortcuts != nil {
            legacy.append(row)
          }
        }
      }
    }
    return ActivationReview(
      runnableWorkflows: runnable, keyboardOnlyWorkflows: keyboardOnly,
      workflowsRequiringInlineShellApproval: requiresShellApproval,
      legacyTriggerWorkflows: legacy,
      applicationActivation: activation.flatMap { candidate in
        runnable.contains(where: { $0.id == candidate.workflowID }) ? candidate : nil
      },
      keyboardActivations: resolveKeyboardActivations(keyboardCandidates(), activeModeID: nil, preview: true),
      keyboardSequenceActivations: keyboardSequenceActivations(),
    )
  }

  /// Find unambiguous explicit chords in saved order. The caller must also enforce approval.
  func keyboardActivations(activeModeID: String? = nil) -> [KeyboardActivation] {
    resolveKeyboardActivations(keyboardCandidates(), activeModeID: activeModeID)
  }

  /// Check whether the Editor can offer its single-chord picker, including the v3 import pilot.
  func checkKeyboardShortcutEligibility(at address: ConfigurationWriter.WorkflowAddress) throws {
    _ = try keyboardShortcutTarget(at: address)
  }

  private func keyboardShortcutTarget(
    at address: ConfigurationWriter.WorkflowAddress,
  ) throws -> (workflow: ConfigurationDocument.Workflow, isImported: Bool) {
    let workflow = try workflow(at: address)
    guard !workflow.id.isEmpty, workflowIDCounts[workflow.id] == 1, workflow.importedKeyboardRoute == nil else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
    }

    if importedKeyboardShortcutWorkflows.contains(where: { $0.id == workflow.id }) {
      return (workflow, true)
    }

    guard workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          workflow.keyboardActivation?.isImportedWorkflowShortcut != true, workflow.keyboardActivation?.modeID == nil,
          workflow.keyboardActivation?.bundleIdentifier.map(Self.isExactBundleID) ?? true,
          explicitActivationWorkflows.contains(where: { $0.id == workflow.id }),
          workflow.supportsExplicitChord() || workflow.needsConsumingPeekShortcut
          || (workflow.keyboardActivation?.consumesInput == true && workflow.keyboardPeek != nil)
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    return (workflow, false)
  }

  func canClearKeyboardShortcut(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    guard let workflow = try? workflow(at: address), let chord = workflow.keyboardActivation else { return false }

    return chord.modeID == nil && workflow.keyboardModeActivation == nil && workflow.keyboardSequenceActivation == nil
  }

  mutating func clearKeyboardShortcut(at address: ConfigurationWriter.WorkflowAddress) throws {
    guard canClearKeyboardShortcut(at: address) else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    try editWorkflow(at: address) { $0.keyboardActivation = nil }
    // Removing a claim may expose a previously shadowed or conflicting route.
    requiresActivationReview = true
  }

  /// Save a picker-authored chord and require activation review when the chord changes.
  mutating func setKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress, keyCode: UInt16,
    modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) throws {
    let (workflow, isImported) = try keyboardShortcutTarget(at: address)
    guard Self.isValidKeyboardChord(keyCode: keyCode, modifiers: modifiers) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
    }

    let original = workflow.keyboardActivation
    var chord = ConfigurationDocument.Workflow.KeyboardActivation(
      keyCode: keyCode, modifiers: modifiers, bundleIdentifier: original?.bundleIdentifier,
      consumesInput: workflow.needsConsumingPeekShortcut ? true : original?.consumesInput,
    )
    guard !importedKeyboardRootIsReserved(.init(
      code: keyCode,
      modifiers: modifiers,
      bundle: chord.bundleIdentifier,
      acceptsFnAlias: !(chord.consumesInput == true && workflow
        .keyboardPeek != nil)
    ))
    else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    if isImported { chord.isImportedWorkflowShortcut = true }
    if original?.keyCode == keyCode, original.map({ Set($0.modifiers) }) == Set(modifiers) {
      guard keyboardActivations().contains(where: { $0.workflowID == address.workflowID }) else {
        throw ConfigurationWriter.SaveError.keyboardShortcutConflict
      }

      return
    }

    var edited = self
    try edited.editWorkflow(at: address) { $0.keyboardActivation = chord }
    guard edited.keyboardActivations().contains(where: { $0.workflowID == address.workflowID }),
          preservesOtherKeyboardRoutes(in: edited, editing: address.workflowID, from: original, to: chord)
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    edited.requiresActivationReview = true
    self = edited
  }

  /// Includes declared modes with conflicting chords so selecting them still fails closed.
  var keyboardModeIDs: Set<String> { Set(keyboardCandidates().compactMap(\.chord.modeID)) }

  struct KeyboardMode: Identifiable, Sendable {
    public struct Binding: Identifiable, Sendable {
      public struct ID: Hashable, Sendable {
        let groupID: String
        let workflowID: String
        let occurrence: Int
      }

      public let id: ID
      public let workflowName: String
      public let groupName: String
      public let chord: ConfigurationDocument.Workflow.KeyboardActivation
      /// Nil when the saved binding cannot be installed. An empty set means no app exclusions.
      public let excludedBundleIdentifiers: Set<String>?
    }

    public let id: String
    public let bindings: [Binding]
  }

  /// Report saved mode bindings, including disabled or conflicting entries, without querying the Service.
  func configuredKeyboardModes(in configurationID: String) -> [KeyboardMode] {
    guard let configuration = configurations.first(where: { $0.id == configurationID }) else { return [] }

    var bindings: [String: [KeyboardMode.Binding]] = [:]
    var occurrences: [String: [String: Int]] = [:]
    let candidates = keyboardCandidates().filter { $0.chord.modeID != nil }
    let available = resolveKeyboardActivations(candidates, activeModeID: nil, preview: true)
    let routes = Dictionary(uniqueKeysWithValues: available.map { ($0.workflowID, $0) })
    for group in configuration.groups {
      for workflow in group.workflows {
        guard let chord = workflow.keyboardModeActivation, let modeID = chord.modeID, !modeID.isEmpty else { continue }

        let occurrence = occurrences[group.id, default: [:]][workflow.id, default: 0]
        occurrences[group.id, default: [:]][workflow.id] = occurrence + 1
        bindings[modeID, default: []].append(.init(
          id: .init(groupID: group.id, workflowID: workflow.id, occurrence: occurrence),
          workflowName: workflow.name, groupName: group.name, chord: chord,
          excludedBundleIdentifiers: routes[workflow.id]?.excludedBundleIdentifiers,
        ))
      }
    }
    return bindings.keys.sorted().map { KeyboardMode(id: $0, bindings: bindings[$0, default: []]) }
  }

  func checkKeyboardSequenceEligibility(at address: ConfigurationWriter.WorkflowAddress) throws {
    let workflow = try workflow(at: address)
    guard workflow.importedKeyboardRoute == nil, workflow.keyboardActivation == nil,
          workflow.keyboardModeActivation == nil,
          workflowIDCounts[workflow.id] == 1,
          (explicitKeyboardWorkflows + heldWorkflowsInImportedConfigurations).contains(where: { $0.id == workflow.id })
    else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence
    }
  }

  func canClearKeyboardSequence(at address: ConfigurationWriter.WorkflowAddress) -> Bool {
    guard let workflow = try? workflow(at: address) else { return false }

    return workflow.keyboardSequenceActivation != nil && workflow.keyboardActivation == nil && workflow
      .keyboardModeActivation == nil
  }

  mutating func clearKeyboardSequence(at address: ConfigurationWriter.WorkflowAddress) throws {
    guard canClearKeyboardSequence(at: address) else { throw ConfigurationWriter.SaveError.unsupportedKeyboardSequence }

    try editWorkflow(at: address) { $0.keyboardSequenceActivation = nil }
    requiresActivationReview = true
  }

  mutating func setKeyboardSequence(
    at address: ConfigurationWriter.WorkflowAddress,
    sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) throws {
    try checkKeyboardSequenceEligibility(at: address)
    guard Self.isValidKeyboardSequence(sequence) else { throw ConfigurationWriter.SaveError.invalidKeyboardSequence }

    var edited = self
    try edited.editWorkflow(at: address) { $0.keyboardSequenceActivation = sequence }
    let workflowID = address.workflowID
    let before = keyboardSequenceActivations()
    let after = edited.keyboardSequenceActivations()
    guard let route = after.first(where: { $0.workflowID == workflowID }),
          Self.sameKeyboardSequenceCoverage(
            before.filter { $0.workflowID != workflowID },
            after.filter { $0.workflowID != workflowID }
          )
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    if let original = before.first(where: { $0.workflowID == workflowID }),
       original.signature == route.signature, original.sequence.bundleIdentifier == sequence.bundleIdentifier,
       original.sequence.consumesInput == sequence.consumesInput,
       (original.sequence.heldLeader == true) == (sequence.heldLeader == true),
       original.sequence.minimumHoldMilliseconds == sequence.minimumHoldMilliseconds,
       (original.sequence.allowRepeat == true) == (sequence.allowRepeat == true) { return }

    edited.requiresActivationReview = true
    self = edited
  }

  private static func isValidKeyboardSequence(
    _ sequence: ConfigurationDocument.Workflow
      .KeyboardSequenceActivation
  ) -> Bool {
    ConfigurationDocument.Workflow.KeyboardSequenceActivation.supportedLengths.contains(sequence.chords.count)
      && (sequence.heldLeader == true || sequence.chords.first?.modifiers.contains(where: { $0 != .shift }) == true)
      &&
      (sequence
        .heldLeader != true ||
        (sequence.chords.count == 2 && sequence.chords[0].keyCode != sequence.chords[1].keyCode && sequence
          .leaderKey != true))
      && (sequence.minimumHoldMilliseconds.map { sequence.heldLeader == true && (0 ... 60000).contains($0) } ?? true)
      && (sequence.allowRepeat != true || sequence.heldLeader == true)
      && sequence.chords.allSatisfy { $0.keyCode < 128 && Set($0.modifiers).count == $0.modifiers.count }
      && (sequence.leaderKey != true || sequence.bundleIdentifier != nil)
      && (sequence.bundleIdentifier.map(isExactBundleID) ?? true)
  }

  /// Resolve sequences without replacing existing shorter activation claims.
  func keyboardSequenceActivations() -> [KeyboardSequenceActivation] {
    let counts = workflowIDCounts
    let chords = keyboardCandidates()
    var candidates: [KeyboardSequenceActivation] = []
    var blocked: Set<String> = []
    for workflow in explicitActivationWorkflows + heldWorkflowsInImportedConfigurations
      .filter({ $0.keyboardSequenceActivation?.heldLeader == true }) {
      guard workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
            let sequence = workflow.keyboardSequenceActivation, Self.isValidKeyboardSequence(sequence),
            let first = sequence.chords.first,
            !importedKeyboardRootIsReserved(.init(
              code: first.keyCode,
              modifiers: first.modifiers,
              bundle: sequence.bundleIdentifier,
              acceptsFnAlias: false
            )) else { continue }

      if workflow.commands.contains(where: \.hasConflictingIdentity) {
        blocked.insert(workflow.id)
      }
      else if !(sequence.heldLeader == true ? workflow.supportsSequenceActivation : workflow.executionSupport
        .supportsKeyboardActivation) {
        continue
      }
      let prefix = Set(first.modifiers)
      let scope = sequence.bundleIdentifier
      guard !chords.contains(where: { route in
        let otherScope = route.chord.bundleIdentifier
        let modifiers = Set(route.chord.modifiers)
        let sequenceModifiers = route.peek != nil || modifiers.contains(.function) ? prefix : prefix
          .subtracting([.function])
        return route.chord.keyCode == first.keyCode && modifiers == sequenceModifiers
          && (scope == nil || otherScope == nil || scope == otherScope)
      }) else { continue }

      candidates.append(.init(workflowID: workflow.id, sequence: sequence))
    }
    let compatible = candidates.filter { candidate in
      guard candidate.sequence.consumesInput else { return true }

      let signature = candidate.signature
      let scope = candidate.sequence.bundleIdentifier
      // A prefix must not suppress input that belongs to a listen-only binding.
      return !candidates.contains { other in
        (!other.sequence
          .consumesInput || (other.sequence.heldLeader == true) != (candidate.sequence.heldLeader == true))
          && (scope == nil || other.sequence.bundleIdentifier == nil || other.sequence.bundleIdentifier == scope)
          && other.signature.first == signature.first
      }
    }
    let claims = compatible.reduce(into: [[KeyboardSequenceActivation.ChordSignature]: [String?: Int]]()) {
      $0[$1.signature, default: [:]][$1.sequence.bundleIdentifier, default: 0] += 1
    }
    let resolved: [KeyboardSequenceActivation] = compatible.compactMap { candidate in
      let scope = candidate.sequence.bundleIdentifier
      guard let scopes = claims[candidate.signature], scopes[scope] == 1,
            counts[candidate.workflowID] == 1 else { return nil }

      var route = candidate
      if scope == nil { route.excludedBundleIdentifiers = Set(scopes.keys.compactMap(\.self)) }
      return route
    }

    // A shorter binding must run immediately. Do not install a longer chain
    // in an app where the shorter one would cut it off.
    var reachable: [KeyboardSequenceActivation] = []
    for var route in resolved.sorted(by: { $0.sequence.chords.count < $1.sequence.chords.count }) {
      let signature = route.signature
      let prefixes = reachable.filter { shorter in
        let prefix = shorter.signature
        return prefix.count < signature.count && signature.starts(with: prefix)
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
    let routesByID = Dictionary(uniqueKeysWithValues: reachable.map { ($0.workflowID, $0) })
    return resolved.compactMap { blocked.contains($0.workflowID) ? nil : routesByID[$0.workflowID] }
  }

  private var explicitActivationWorkflows: [ConfigurationDocument.Workflow] {
    configurations.filter { $0.userModes == nil }
      .flatMap(\.groups)
      .filter { $0.isEnabled && $0.rule == nil && $0.userModes == nil }
      .flatMap(\.workflows)
      .filter { $0.isEnabled && !$0.id.isEmpty }
  }

  private var explicitKeyboardWorkflows: [ConfigurationDocument.Workflow] {
    explicitActivationWorkflows.filter(\.supportsSequenceActivation)
  }

  private var heldWorkflowsInImportedConfigurations: [ConfigurationDocument.Workflow] {
    configurations.filter { $0.userModes != nil && $0.legacyFields == nil }
      .flatMap(\.groups)
      .filter { $0.isEnabled && $0.rule == nil && $0.userModes == nil && $0.legacyFields == nil }
      .flatMap(\.workflows)
      .filter { $0.isEnabled && !$0.id.isEmpty && $0.supportsSequenceActivation }
  }

  private var importedKeyboardShortcutWorkflows: [ConfigurationDocument.Workflow] {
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

  private static func isValidKeyboardChord(
    keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) -> Bool {
    keyCode < 128 && modifiers.contains(where: { $0 != .shift }) && Set(modifiers).count == modifiers.count
  }

  private func keyboardCandidates() -> [KeyboardActivation] {
    let native = explicitActivationWorkflows.filter { $0.keyboardActivation?.isImportedWorkflowShortcut != true }
    let imported = importedKeyboardShortcutWorkflows
      .filter { $0.keyboardActivation?.isImportedWorkflowShortcut == true }
    return reviewedOriginalBindings + (native + imported).compactMap { workflow in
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
              acceptsFnAlias: peek == nil
            )),
            peek != nil || workflow.supportsExplicitChord(allowsRepeatLast: workflow.keyboardActivation != nil) ||
            workflow.commands.contains(where: \.hasConflictingIdentity) else { return nil }

      return .init(workflowID: workflow.id, workflowName: workflow.name, chord: chord, peek: peek)
    }
  }

  private func resolveKeyboardActivations(
    _ candidates: [KeyboardActivation], activeModeID: String?, preview: Bool = false,
  ) -> [KeyboardActivation] {
    let counts = workflowIDCounts
    let blocked = Set(
      explicitActivationWorkflows.lazy.filter { $0.commands.contains(where: \.hasConflictingIdentity) }
        .map(\.id)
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
      if !preview, modeID == nil, let activeModeID,
         let claims = scopeCounts[.init(signature: candidate.signature, modeID: activeModeID)] {
        // Claims override ordinary bindings even when a conflict prevents a mode route.
        guard claims[nil] == nil, scope.map({ claims[$0] == nil }) ?? true else { return nil }

        if scope == nil { exclusions.formUnion(claims.keys.compactMap(\.self)) }
      }
      if scope == nil {
        // A conflicting app-specific claim must not fall back to the global workflow.
        route.excludedBundleIdentifiers = exclusions
      }
      return route
    }
  }

  private func preservesOtherKeyboardRoutes(
    in edited: Self, editing workflowID: String, from original: ConfigurationDocument.Workflow.KeyboardActivation?,
    to chord: ConfigurationDocument.Workflow.KeyboardActivation,
  ) -> Bool {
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
        $0.workflowID == $1.workflowID && $0.excludedBundleIdentifiers == $1.excludedBundleIdentifiers
      }) else { return false }

      // The Service also installs Fn aliases for non-Peek chords, with exact app scope taking priority.
      let scopes: [String?] = [nil] + Set((before + after).compactMap(\.chord.bundleIdentifier)).map(Optional.some)
      for signature in fnSignatures {
        for scope in scopes {
          let old = Self.fnRoute(signature, in: scope, routes: before)
          let new = Self.fnRoute(signature, in: scope, routes: after)
          if (old == workflowID ? nil : old) != (new == workflowID ? nil : new) { return false }
        }
      }
    }
    return Self.sameKeyboardSequenceCoverage(keyboardSequenceActivations(), edited.keyboardSequenceActivations())
  }

  private static func sameKeyboardSequenceCoverage(
    _ before: [KeyboardSequenceActivation],
    _ after: [KeyboardSequenceActivation]
  ) -> Bool {
    before.elementsEqual(after, by: {
      $0.workflowID == $1.workflowID && $0.excludedBundleIdentifiers == $1.excludedBundleIdentifiers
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
    var candidates: [ApplicationActivation] = explicitActivationWorkflows.compactMap { workflow in
      guard let bundleID = workflow.applicationActivationBundleID, bundleID != serviceID,
            Self.isExactBundleID(bundleID),
            workflow.executionSupport.supportsApplicationActivation else { return nil }

      return .init(workflowID: workflow.id, bundleIdentifier: bundleID, contexts: ["frontMost"], companion: nil)
    }
    // A mode definition does not scope a group that has no mode rule.
    if configurations.count == 1, let configuration = configurations.first, configuration.legacyFields == nil {
      for group in configuration.groups
        where group.isEnabled && group.rule == nil && group.userModes == nil && group.legacyFields == nil {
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

extension ConfigurationDocument.Workflow {
  var applicationCompanionCommand: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, case let .application(command) = row.content,
          command.action == .open, command.supportsManualExecution,
          command.modifiers == [.background, .hidden, .onlyIfNotRunning],
          command.meta.notification == nil, command.meta.delay == nil, command.meta.variableName == nil,
          command.application.path.hasPrefix("/"),
          ConfigurationFile.isExactBundleID(command.application.bundleIdentifier) else { return nil }

    return command
  }
}

public extension ConfigurationDocument.Workflow {
  fileprivate var supportsSequenceActivation: Bool {
    let support = executionSupport
    if case let .steps(steps) = support, steps.count == 1, case .keyboardSequence = steps[0] { return true }
    return support.supportsKeyboardActivation
  }

  fileprivate func supportsExplicitChord(allowsRepeatLast: Bool = true) -> Bool {
    let support = executionSupport
    if case .repeatLastWorkflow = support { return allowsRepeatLast }

    return support.supportsKeyboardActivation
  }

  internal var keyboardPeek: Command.Application? {
    var variables: Set<String> = []
    guard case let .steps(steps) = executionSupport(
            variables: &variables,
            allowsPeek: true,
            resolveChild: { _, _ in nil }
          ),
          steps.count == 1, case let .application(command) = steps[0],
          command.action == .peek, ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          command.modifiers.isSubset(of: ConfigurationFile.keyboardPeekModifiers)
    else { return nil }

    return command
  }

  enum ExecutionSupport: Sendable {
    case unsupported
    case repeatLastWorkflow
    case steps([ExecutionStep])

    public var editorRunBlocker: ConfigurationFile.RunBlocker? {
      switch self {
      case .unsupported: .unsupported
      case .repeatLastWorkflow: .requiresExternalContext
      case let .steps(steps): steps.allSatisfy(\.canRunFromEditor) ? nil : .requiresExternalContext
      }
    }

    /// The planner has no consent store. These steps must be authorized before dispatch.
    public var literalInlineShellCommandIDsRequiringApproval: [String] {
      guard case let .steps(steps) = self else { return [] }

      return steps.compactMap { step in
        switch step {
        case let .literalInlineShell(_, _, commandID): commandID
        case let .appleScript(command) where command.isSupportedAppleScriptFile: command.id
        default: nil
        }
      }
    }

    var isRunnable: Bool {
      switch self {
      case .unsupported: false
      case .repeatLastWorkflow: true
      case let .steps(steps): !steps.isEmpty
      }
    }

    /// The execution plan is safe for the normal keyboard dispatcher.
    public var supportsKeyboardActivation: Bool {
      guard case let .steps(steps) = self, !steps.isEmpty else { return false }

      if steps.count == 1, case let .application(command) = steps[0] {
        return command.action == .open && command.modifiers.isDisjoint(with: [.background, .hidden])
      }
      if steps.count == 1, case .openNotification = steps[0] { return true }
      if steps.count == 1, case .openNotificationDetails = steps[0] { return true }

      return steps.allSatisfy { step in
        guard case let .windowFocus(kind, _) = step else { return false }

        return kind.cycleAction != nil
      }
    }

    fileprivate var supportsApplicationActivation: Bool {
      guard case let .steps(steps) = self, steps.count == 1,
            case let .windowFocus(kind, _) = steps[0] else { return false }

      return kind.cycleAction != nil
    }
  }

  enum ExecutionStep: Sendable {
    case windowFocus(Command.WindowFocus.Kind, metadata: Command.Metadata)
    case windowTiling(Command.WindowTiling)
    case windowManagement(Command.WindowManagement)
    case windowTidy(Command.WindowTidy)
    case windowSystem(Command.WindowSystem)
    case dock(ConfigurationDocument.CommandRow.DockAction, metadata: Command.Metadata)
    case showNotificationCenter(Command.Metadata)
    case navigation(ConfigurationDocument.CommandRow.NavigationAction, metadata: Command.Metadata)
    case dismissNotification(Command.Metadata)
    case openNotification(Command.Metadata)
    case openNotificationDetails(Command.Metadata)
    case inputSource(Command.InputSource)
    case keyboardSequence(Command.KeyboardSequence)
    case open(Command.Open)
    case application(Command.Application)
    case text(Command.Text.Insertion)
    case shortcut(Command.Shortcut)
    case appleScript(Command.Script)
    case literalInlineShell(Command.Script, workflowID: String, commandID: String)
    case mouseClick(Command.Mouse)
    case menuBar(Command.MenuBar)
    case uiElement(Command.UIElement)
    case activateLastApplication(Command.Metadata)
    case legacyUserMode(
      ConfigurationDocument.CommandRow.LegacyUserModeAction, configurationID: String, modeID: String,
      metadata: Command.Metadata,
    )
    indirect case runWorkflow(Command.WorkflowCall, steps: [ExecutionStep])

    fileprivate var canRunFromEditor: Bool {
      // shortcut: The Editor has no focus handoff; allow only explicitly targeted actions until it does.
      switch self {
      case let .open(command): Command.ContextVariable.referenced(in: command.path).isEmpty
      case let .application(command): !command.modifiers.contains(.switchSpace)
      case .legacyUserMode: true
      case let .runWorkflow(_, steps): steps.allSatisfy(\.canRunFromEditor)
      default: false
      }
    }
  }

  var executionSupport: ExecutionSupport {
    var variables: Set<String> = []
    return executionSupport(variables: &variables) { _, _ in nil }
  }

  /// Examine saved rows before enabled filtering. `kind` retains the original
  /// v3 envelope even when an imported command has a different v4 representation.
  var hasOnlyRepeatableCommands: Bool {
    commands.allSatisfy { row in
      guard row.kind != "builtInCommand", row.kind != "bundledCommand" else { return false }

      switch row.content {
      case .inputSource, .keyboardSequence, .open, .text, .shortcut, .activateLastApplication, .windowTiling:
        return true
      case .openNotification, .dismissNotification:
        return commands.count == 1
      case .windowFocus:
        return importedKeyboardRoute != nil && importedOriginalWindowFocus != nil
      case let .application(command): return command.supportsManualExecution
      case let .script(command): return command.isSupportedInlineAppleScript
      case let .mouse(command): return command.isSupportedSavedLeftClick
      case let .menuBar(command): return command.isSupportedSavedMenuPath
      case let .uiElement(command): return command.isValid
      case let .windowManagement(command):
        if case .moveToNextDisplay = command.kind { return true }
        return false
      case .navigation, .appFocus, .windowTidy, .windowSystem, .dock, .showNotificationCenter,
           .openNotificationDetails, .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace,
           .legacyUserMode, .repeatLastWorkflow, .runWorkflow, .unsupported, .invalid:
        return false
      }
    }
  }

  fileprivate func executionSupport(
    variables: inout Set<String>, allowsPeek: Bool = false, allowsLiteralInlineShell: Bool = true,
    legacyUserModeOwner: (id: String, modeIDs: Set<String>)? = nil,
    resolveChild: (String, inout Set<String>) -> [ExecutionStep]?,
  ) -> ExecutionSupport {
    guard importedKeyboardRoute?.modeLaunch == nil,
          !commands.contains(where: \.hasConflictingIdentity) else { return .unsupported }

    var steps: [ExecutionStep] = []
    func append(_ step: ExecutionStep, metadata: Command.Metadata) {
      steps.append(step)
      if let name = metadata.variableName { variables.insert(name) }
    }

    for row in commands where row.isEffectivelyEnabled {
      switch row.content {
      case let .windowFocus(command):
        guard command.kind.isSupportedManually else { return .unsupported }

        append(.windowFocus(command.kind, metadata: command.meta), metadata: command.meta)
      case let .windowTiling(command):
        append(.windowTiling(command), metadata: command.meta)
      case let .windowManagement(command):
        guard command.kind.isValid else { return .unsupported }

        append(.windowManagement(command), metadata: command.meta)
      case let .windowTidy(command):
        guard command.rules.allSatisfy(\.isValid) else { return .unsupported }

        append(.windowTidy(command), metadata: command.meta)
      case let .windowSystem(command):
        append(.windowSystem(command), metadata: command.meta)
      case let .dock(action, metadata):
        guard metadata.supportsSavedStatusOutput else { return .unsupported }

        append(.dock(action, metadata: metadata), metadata: metadata)
      case let .showNotificationCenter(metadata):
        guard metadata.supportsSavedStatusOutput else { return .unsupported }

        append(.showNotificationCenter(metadata), metadata: metadata)
      case let .navigation(action, metadata):
        guard action.isValid, metadata.supportsSavedStatusOutput else { return .unsupported }

        append(.navigation(action, metadata: metadata), metadata: metadata)
      case let .dismissNotification(metadata):
        append(.dismissNotification(metadata), metadata: metadata)
      case let .openNotification(metadata):
        append(.openNotification(metadata), metadata: metadata)
      case let .openNotificationDetails(metadata):
        append(.openNotificationDetails(metadata), metadata: metadata)
      case let .inputSource(command):
        guard command.isValid else { return .unsupported }

        append(.inputSource(command), metadata: command.meta)
      case let .keyboardSequence(command):
        guard command.isValid else { return .unsupported }

        append(.keyboardSequence(command), metadata: command.meta)
      case let .open(command):
        guard row.preservesSavedNotification(command.meta, kind: "openCommand"),
              command.supportsSavedDestination(variables: variables),
              command.application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true
        else { return .unsupported }

        append(.open(command), metadata: command.meta)
      case let .application(command):
        guard command.supportsManualExecution || (allowsPeek && command.action == .peek) else { return .unsupported }

        append(.application(command), metadata: command.meta)
      case .appFocus: return .unsupported
      case let .text(command):
        guard case let .insertText(insertion) = command.kind else { continue }
        guard insertion.isValid else { return .unsupported }

        if !insertion.input.isEmpty { append(.text(insertion), metadata: insertion.meta) }
      case let .shortcut(command):
        guard command.isValid else { return .unsupported }

        append(.shortcut(command), metadata: command.meta)
      case let .script(command):
        guard row.preservesSavedNotification(command.meta, kind: "scriptCommand") else { return .unsupported }

        if command
          .isSupportedInlineAppleScript ||
          (allowsLiteralInlineShell && commands.count == 1 && row.reviewedAppleScriptFile != nil) {
          append(.appleScript(command), metadata: command.meta)
        } else {
          guard allowsLiteralInlineShell, !id.isEmpty, row.inlineShellRevision != nil,
                ConfigurationFile.uniqueIndex(row.id, in: commands) != nil,
                let shell = row.editableLiteralInlineShell,
                !variables.contains(where: { shell.source.contains("$" + $0) })
          else { return .unsupported }

          append(.literalInlineShell(command, workflowID: id, commandID: row.id), metadata: command.meta)
        }
      case let .mouse(command):
        guard command.isSupportedSavedClick else { return .unsupported }

        append(.mouseClick(command), metadata: command.meta)
      case let .menuBar(command):
        guard command.isSupportedSavedMenuPath else { return .unsupported }

        append(.menuBar(command), metadata: command.meta)
      case let .uiElement(command):
        guard command.isValid else { return .unsupported }

        append(.uiElement(command), metadata: command.meta)
      case let .activateLastApplication(metadata):
        append(.activateLastApplication(metadata), metadata: metadata)
      case let .legacyUserMode(action, modeID, metadata):
        guard let owner = legacyUserModeOwner, owner.modeIDs.contains(modeID), metadata.supportsSavedStatusOutput else {
          return .unsupported
        }

        append(
          .legacyUserMode(action, configurationID: owner.id, modeID: modeID, metadata: metadata),
          metadata: metadata
        )
      case .repeatLastWorkflow:
        return commands.count == 1 ? .repeatLastWorkflow : .unsupported
      case let .runWorkflow(command):
        guard command.isValid, let child = resolveChild(command.workflowID, &variables) else { return .unsupported }

        append(.runWorkflow(command, steps: child), metadata: command.meta)
      case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace, .unsupported, .invalid:
        return .unsupported
      }
    }
    if steps.count > 1, steps.contains(where: { if case .uiElement = $0 { true } else { false } }) {
      // Only button presses can share the original window across steps.
      var buttonIDs = Set<String>()
      guard steps.allSatisfy({ step in
        guard case let .uiElement(command) = step else { return false }

        return command.role != .staticText && !command.id.isEmpty && buttonIDs.insert(command.id).inserted
      }) else { return .unsupported }
    }
    return .steps(steps)
  }
}

private extension ConfigurationDocument.CommandRow {
  func preservesSavedNotification(_ metadata: Command.Metadata, kind: String) -> Bool {
    guard let legacyPayload else { return true }

    // Older imports could decode an unknown option as nil. Check the retained bytes before dispatch.
    let data = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
          let meta = envelope[kind]?["meta"] as? [String: Any] else { return false }
    guard let option = meta["notification"], !(option is NSNull) else { return metadata.notification == nil }
    guard let saved = option as? String else { return false }

    return saved == metadata.notification?.rawValue
  }
}

extension Command.Metadata {
  var supportsSavedStatusOutput: Bool {
    delay.map { $0 >= 0 && $0 < Double(Int64.max) } ?? true
  }
}

extension Command.Open {
  func supportsSavedDestination(variables: @autoclosure () -> Set<String>) -> Bool {
    literalURL != nil || (!path.utf8.contains(0) && (
      !Command.ContextVariable.referenced(in: path).isEmpty || variables()
        .contains { !$0.isEmpty && path.contains("$" + $0) }
    ))
  }
}

extension Command.Script {
  var isSupportedAppleScriptFile: Bool {
    guard case .appleScript(.regular) = kind, case let .path(path) = source,
          !path.utf8.contains(0), path.lowercased().hasSuffix(".scpt"),
          path.hasPrefix("/") || path.hasPrefix("~/") else { return false }

    return true
  }

  var isSupportedInlineAppleScript: Bool {
    guard case .appleScript(.regular) = kind, case let .inline(source) = source else { return false }

    return ConfigurationFile.isValidInlineAppleScriptSource(source)
  }
}

extension Command.Mouse {
  var isSupportedSavedLeftClick: Bool {
    guard case let .click(.focused(anchor)) = kind else { return false }

    if case .custom = anchor { return false }

    return true
  }

  var isSupportedSavedClick: Bool {
    switch kind {
    case .click(.focused), .rightClick(.focused), .doubleClick(.focused):
      true
    }
  }
}

extension Command.MenuBar {
  var isSupportedSavedMenuPath: Bool {
    guard !tokens.isEmpty, application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true else {
      return false
    }

    return tokens.allSatisfy { token in
      switch token {
      case let .menuItem(name): Self.isValidMenuItemName(name)
      case let .menuItems(name, fallback):
        Self.isValidMenuItemName(name) && Self.isValidMenuItemName(fallback)
      }
    }
  }
}
