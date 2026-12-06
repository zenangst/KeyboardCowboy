import Commands
import Foundation
import WorkspacesFeature

public extension ConfigurationFile {
  static let serviceBundleIdentifier = "com.zenangst.keyboardcowboy.v4"

  struct ActivationReview: Sendable {
    public struct Workflow: Sendable {
      public let id: String
      public let name: String
      public let groupName: String
      public let configurationName: String
    }

    public let runnableWorkflows: [Workflow]
    public let legacyTriggerWorkflows: [Workflow]
    public let applicationActivation: ApplicationActivation?
    public let keyboardActivations: [KeyboardActivation]
    public let keyboardSequenceActivations: [KeyboardSequenceActivation]
  }

  struct ApplicationActivation: Sendable {
    public let workflowID: String
    public let bundleIdentifier: String
  }

  struct KeyboardActivation: Sendable {
    public let workflowID: String
    public let chord: ConfigurationDocument.Workflow.KeyboardActivation
    public fileprivate(set) var movesWorkspace = false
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

  /// Validate nested manual runs against this one immutable file. A child can
  /// refer to variables already produced by its parent or an earlier child.
  func executionSupport(for workflow: ConfigurationDocument.Workflow) -> ConfigurationDocument.Workflow.ExecutionSupport {
    guard workflow.commands.contains(where: {
      switch $0.content {
      case .runWorkflow, .assignWorkspace: true
      default: false
      }
    }) else { return workflow.executionSupport }

    typealias Workflow = ConfigurationDocument.Workflow
    let entries = configurations.flatMap(\.groups).flatMap { group in
      group.workflows.map { (workflow: $0, groupEnabled: group.isEnabled) }
    }
    let byID = Dictionary(grouping: entries) { $0.workflow.id }
    let assignable = Set(enabledWorkspacesByID.filter { $0.value.count == 1 }.keys)
    var remainingCalls = 256
    func plan(_ current: Workflow, ancestors: Set<String>, variables: inout Set<String>) -> Workflow.ExecutionSupport {
      guard ancestors.count < 16, !ancestors.contains(current.id) else { return .unsupported }

      let path = ancestors.union([current.id])
      return current.executionSupport(variables: &variables, assignableWorkspaces: assignable) { id, variables in
        guard remainingCalls > 0, let matches = byID[id], matches.count == 1, let target = matches.first,
              target.groupEnabled, target.workflow.isEnabled else { return nil }

        remainingCalls -= 1
        guard case .steps(let steps) = plan(target.workflow, ancestors: path, variables: &variables) else { return nil }

        return steps
      }
    }
    var variables: Set<String> = []
    return plan(workflow, ancestors: [], variables: &variables)
  }

  /// Seed only an explicitly approved, unambiguous default. This does not run the workflow.
  var defaultDynamicWorkspace: Workspaces.SavedWorkspace? {
    guard !requiresActivationReview else { return nil }

    let grouped = enabledWorkspacesByID
    let defaults = grouped.values.flatMap { $0 }.filter(\.defaultForDynamicWorkspace)
    guard defaults.count == 1, let workspace = defaults.first, grouped[workspace.id]?.count == 1 else { return nil }

    return workspace
  }

  private var enabledWorkspacesByID: [String: [Workspaces.SavedWorkspace]] {
    let workspaces = configurations.flatMap(\.groups).filter(\.isEnabled)
      .flatMap(\.workflows).filter(\.isEnabled).flatMap(\.commands).compactMap { row -> Workspaces.SavedWorkspace? in
        guard row.isEnabled != false, case .workspace(let workspace, let metadata) = row.content,
              metadata.isEnabled, workspace.supportsManualActivation else { return nil }

        return workspace
      }
    return Dictionary(grouping: workspaces, by: \.id)
  }

  /// Describe effects the current Service supports after approval, without changing any settings.
  func activationReview() -> ActivationReview {
    var runnable: [ActivationReview.Workflow] = []
    var legacy: [ActivationReview.Workflow] = []
    let counts = workflowIDCounts
    for configuration in configurations {
      for group in configuration.groups {
        for workflow in group.workflows {
          let row = ActivationReview.Workflow(
            id: workflow.id, name: workflow.name, groupName: group.name, configurationName: configuration.name,
          )
          if group.isEnabled, workflow.isEnabled, !workflow.id.isEmpty, counts[workflow.id] == 1,
             executionSupport(for: workflow).isRunnable {
            runnable.append(row)
          }
          if workflow.trigger != nil || workflow.keyboardShortcuts != nil {
            legacy.append(row)
          }
        }
      }
    }
    let activation = applicationActivation()
    let candidates = keyboardCandidates()
    let keyboard = resolveKeyboardActivations(candidates, activeModeID: nil, preview: true)
    return ActivationReview(
      runnableWorkflows: runnable, legacyTriggerWorkflows: legacy,
      applicationActivation: activation.flatMap { candidate in
        runnable.contains(where: { $0.id == candidate.workflowID }) ? candidate : nil
      },
      keyboardActivations: keyboard + workspaceToggleActivations(bases: keyboard, explicit: candidates),
      keyboardSequenceActivations: keyboardSequenceActivations(),
    )
  }

  /// Find unambiguous explicit chords and their Workspace toggles. The caller must enforce approval.
  func keyboardActivations(activeModeID: String? = nil) -> [KeyboardActivation] {
    let candidates = keyboardCandidates()
    let active = resolveKeyboardActivations(candidates, activeModeID: activeModeID)
    let preview = resolveKeyboardActivations(candidates, activeModeID: nil, preview: true)
    let byID = Dictionary(uniqueKeysWithValues: active.map { ($0.workflowID, $0) })
    let toggles = workspaceToggleActivations(bases: preview, explicit: candidates).compactMap { toggle -> KeyboardActivation? in
      guard let base = byID[toggle.workflowID] else { return nil }

      var route = toggle
      route.excludedBundleIdentifiers = base.excludedBundleIdentifiers
      return route
    }
    return active + toggles
  }

  /// Includes declared modes with conflicting chords so selecting them still fails closed.
  var keyboardModeIDs: Set<String> { Set(keyboardCandidates().compactMap(\.chord.modeID)) }

  /// Resolve sequences without replacing existing shorter activation claims.
  func keyboardSequenceActivations() -> [KeyboardSequenceActivation] {
    let counts = workflowIDCounts
    let chords = keyboardCandidates()
    var candidates: [KeyboardSequenceActivation] = []
    for workflow in explicitKeyboardWorkflows {
      guard workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
            let sequence = workflow.keyboardSequenceActivation,
            ConfigurationDocument.Workflow.KeyboardSequenceActivation.supportedLengths.contains(sequence.chords.count),
            let first = sequence.chords.first, first.modifiers.contains(where: { $0 != .shift }),
            sequence.chords.allSatisfy({ $0.keyCode < 128 && Set($0.modifiers).count == $0.modifiers.count }),
            sequence.leaderKey != true || sequence.bundleIdentifier != nil,
            sequence.bundleIdentifier.map(Self.isExactBundleID) ?? true else { continue }

      let prefix = Set(first.modifiers.compactMap {
        ConfigurationDocument.Workflow.KeyboardActivation.Modifier(rawValue: $0.rawValue)
      })
      let scope = sequence.bundleIdentifier
      guard !chords.contains(where: { route in
        let otherScope = route.chord.bundleIdentifier
        let modifiers = Set(route.chord.modifiers)
        let sequenceModifiers = modifiers.contains(.function) ? prefix : prefix.subtracting([.function])
        return route.chord.keyCode == first.keyCode && modifiers == sequenceModifiers
          && (scope == nil || otherScope == nil || scope == otherScope)
      }) else { continue }

      candidates.append(.init(workflowID: workflow.id, sequence: sequence))
    }
    let compatible = candidates.filter { candidate in
      guard candidate.sequence.leaderKey == true else { return true }

      let signature = candidate.signature
      let scope = candidate.sequence.bundleIdentifier
      // A prefix must not suppress input that belongs to a listen-only binding.
      return !candidates.contains { other in
        other.sequence.leaderKey != true
          && (other.sequence.bundleIdentifier == nil || other.sequence.bundleIdentifier == scope)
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
      if scope == nil { route.excludedBundleIdentifiers = Set(scopes.keys.compactMap { $0 }) }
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
    return resolved.compactMap { routesByID[$0.workflowID] }
  }

  private var explicitKeyboardWorkflows: [ConfigurationDocument.Workflow] {
    configurations.filter { $0.userModes == nil }.flatMap(\.groups)
      .filter { $0.isEnabled && $0.rule == nil && $0.userModes == nil }.flatMap(\.workflows)
      .filter { workflow in
        guard workflow.isEnabled, !workflow.id.isEmpty else { return false }

        let support = workflow.executionSupport
        return support.supportsKeyboardActivation
          || (workflow.keyboardSequenceActivation == nil && support.workspaceToggleTarget != nil)
      }
  }

  private func keyboardCandidates() -> [KeyboardActivation] {
    explicitKeyboardWorkflows.compactMap { workflow in
      guard workflow.keyboardSequenceActivation == nil,
            workflow.keyboardActivation == nil || workflow.keyboardModeActivation == nil,
            let chord = workflow.keyboardActivation ?? workflow.keyboardModeActivation,
            (chord.modeID != nil) == (workflow.keyboardModeActivation != nil),
            chord.keyCode < 128,
            chord.modifiers.contains(where: { $0 != .shift }),
            Set(chord.modifiers).count == chord.modifiers.count,
            chord.bundleIdentifier.map(Self.isExactBundleID) ?? true,
            chord.modeID.map(Self.isModeID) ?? true else { return nil }

      return .init(workflowID: workflow.id, chord: chord)
    }
  }

  private func workspaceToggleActivations(
    bases: [KeyboardActivation], explicit: [KeyboardActivation],
  ) -> [KeyboardActivation] {
    typealias Chord = ConfigurationDocument.Workflow.KeyboardActivation
    typealias Modifier = Chord.Modifier
    let tokens: [String: Modifier] = [
      "$": .shift, "r$": .shift, "^": .control, "r^": .control,
      "~": .option, "r~": .option, "@": .command, "r@": .command,
    ]
    let sourceIDs = Set(bases.map(\.workflowID))
    let sources: [String: Workspaces.SavedWorkspace] = Dictionary(uniqueKeysWithValues: explicitKeyboardWorkflows.compactMap { workflow in
      guard sourceIDs.contains(workflow.id), let workspace = workflow.executionSupport.workspaceToggleTarget
      else { return nil }

      return (workflow.id, workspace)
    })
    guard !sources.isEmpty else { return [] }

    func overlaps(_ one: String?, _ two: String?) -> Bool { one == nil || two == nil || one == two }
    func signature(_ keyCode: UInt16, _ modifiers: [Modifier]) -> KeyboardActivation.Signature {
      // Fn fallbacks are shared by the key router. Reserve both spellings.
      .init(keyCode: keyCode, modifiers: Set(modifiers).subtracting([.function]))
    }
    let reserved = explicit.map { (signature($0.chord.keyCode, $0.chord.modifiers), $0.chord.bundleIdentifier) }
      + keyboardSequenceActivations().compactMap { route in
        guard let first = route.sequence.chords.first else { return nil }

        return (signature(first.keyCode, first.modifiers.compactMap { Modifier(rawValue: $0.rawValue) }),
                route.sequence.bundleIdentifier)
      }
    let candidates = bases.flatMap { base -> [KeyboardActivation] in
      guard let workspace = sources[base.workflowID] else { return [] }

      var seen = Set(base.chord.modifiers)
      return workspace.appToggleModifiers.compactMap { token in
        guard let modifier = tokens[token], seen.insert(modifier).inserted else { return nil }

        let chord = Chord(keyCode: base.chord.keyCode, modifiers: base.chord.modifiers + [modifier],
                          bundleIdentifier: base.chord.bundleIdentifier, modeID: base.chord.modeID)
        let key = signature(chord.keyCode, chord.modifiers)
        guard !reserved.contains(where: { $0.0 == key && overlaps($0.1, chord.bundleIdentifier) }) else { return nil }

        return KeyboardActivation(workflowID: base.workflowID, chord: chord, movesWorkspace: true,
                                  excludedBundleIdentifiers: base.excludedBundleIdentifiers)
      }
    }
    let grouped = Dictionary(grouping: candidates) { signature($0.chord.keyCode, $0.chord.modifiers) }
    return candidates.filter { candidate in
      let scope = candidate.chord.bundleIdentifier
      let key = signature(candidate.chord.keyCode, candidate.chord.modifiers)
      return grouped[key]?.filter { overlaps(scope, $0.chord.bundleIdentifier) }.count == 1
    }
  }

  private func resolveKeyboardActivations(
    _ candidates: [KeyboardActivation], activeModeID: String?, preview: Bool = false,
  ) -> [KeyboardActivation] {
    let counts = workflowIDCounts
    let scopeCounts = candidates.reduce(into: [KeyboardActivation.Layer: [String?: Int]]()) {
      $0[$1.layer, default: [:]][$1.chord.bundleIdentifier, default: 0] += 1
    }
    return candidates.compactMap { candidate in
      let scope = candidate.chord.bundleIdentifier
      let modeID = candidate.chord.modeID
      guard preview || modeID == nil || modeID == activeModeID,
            let scopes = scopeCounts[candidate.layer], scopes[scope] == 1,
            counts[candidate.workflowID] == 1 else { return nil }

      var route = candidate
      var exclusions = scope == nil ? Set(scopes.keys.compactMap { $0 }) : []
      if !preview, modeID == nil, let activeModeID,
         let claims = scopeCounts[.init(signature: candidate.signature, modeID: activeModeID)] {
        // Claims override ordinary bindings even when a conflict prevents a mode route.
        guard claims[nil] == nil, scope.map({ claims[$0] == nil }) ?? true else { return nil }

        if scope == nil { exclusions.formUnion(claims.keys.compactMap { $0 }) }
      }
      if scope == nil {
        // A conflicting app-specific claim must not fall back to the global workflow.
        route.excludedBundleIdentifiers = exclusions
      }
      return route
    }
  }

  /// Find the one eligible explicit rule. The caller must also enforce approval.
  func applicationActivation(excluding serviceID: String = Self.serviceBundleIdentifier) -> ApplicationActivation? {
    var candidates: [ApplicationActivation] = []
    for configuration in configurations where configuration.userModes == nil {
      for group in configuration.groups where group.isEnabled && group.rule == nil && group.userModes == nil {
        for workflow in group.workflows where workflow.isEnabled && !workflow.id.isEmpty {
          guard let bundleID = workflow.applicationActivationBundleID, bundleID != serviceID,
                Self.isExactBundleID(bundleID),
                workflow.executionSupport.supportsApplicationActivation else { continue }

          candidates.append(.init(workflowID: workflow.id, bundleIdentifier: bundleID))
        }
      }
    }
    guard candidates.count == 1, let rule = candidates.first,
          workflowIDCounts[rule.workflowID] == 1 else { return nil }

    return rule
  }

  private var workflowIDCounts: [String: Int] {
    configurations.flatMap(\.groups).flatMap(\.workflows).reduce(into: [:]) { $0[$1.id, default: 0] += 1 }
  }

  private static func isModeID(_ id: String) -> Bool {
    let alphanumeric = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    let allowed = CharacterSet(charactersIn: alphanumeric + "._-")
    return id.utf8.count <= 64 && id.first.map(alphanumeric.contains) == true
      && id.unicodeScalars.allSatisfy(allowed.contains)
  }

  private static func isExactBundleID(_ id: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
    return id.contains(".") && id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
      !part.isEmpty && part.unicodeScalars.allSatisfy(allowed.contains)
    }
  }
}

public extension ConfigurationDocument.Workflow {
  enum ExecutionSupport: Sendable {
    case unsupported
    case steps([ExecutionStep])

    fileprivate var isRunnable: Bool {
      guard case .steps(let steps) = self else { return false }

      return !steps.isEmpty
    }

    fileprivate var supportsKeyboardActivation: Bool {
      guard case .steps(let steps) = self, !steps.isEmpty else { return false }
      if steps.count == 1, case let .application(command) = steps[0] {
        return command.action == .open && command.modifiers.isDisjoint(with: [.background, .hidden])
      }

      return steps.allSatisfy { step in
        guard case .windowFocus(let kind, _) = step else { return false }

        return kind.cycleAction != nil
      }
    }

    fileprivate var workspaceToggleTarget: Workspaces.SavedWorkspace? {
      guard case .steps(let steps) = self, steps.count == 1, case .workspace(let workspace, _) = steps[0],
            !workspace.appToggleModifiers.isEmpty else { return nil }

      return workspace
    }

    fileprivate var supportsApplicationActivation: Bool {
      guard case .steps(let steps) = self, steps.count == 1,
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
    case dismissNotification(Command.Metadata)
    case keyboardSequence(Command.KeyboardSequence)
    case open(Command.Open)
    case application(Command.Application)
    case appFocus(Command.AppFocus)
    case workspace(Workspaces.SavedWorkspace, metadata: Command.Metadata)
    case assignWorkspace(workspaceID: String, metadata: Command.Metadata)
    case moveWorkspace(Workspaces.SavedWorkspace, metadata: Command.Metadata)
    case previousWorkspace(Command.Metadata)
    case text(Command.Text.Insertion)
    case shortcut(Command.Shortcut)
    indirect case runWorkflow(Command.WorkflowCall, steps: [ExecutionStep])
  }

  var executionSupport: ExecutionSupport {
    var variables: Set<String> = []
    return executionSupport(variables: &variables) { _, _ in nil }
  }

  fileprivate func executionSupport(
    variables: inout Set<String>, assignableWorkspaces: Set<String> = [],
    resolveChild: (String, inout Set<String>) -> [ExecutionStep]?,
  ) -> ExecutionSupport {
    var steps: [ExecutionStep] = []
    func append(_ step: ExecutionStep, metadata: Command.Metadata) {
      steps.append(step)
      if let name = metadata.variableName, !name.isEmpty { variables.insert(name) }
    }

    for row in commands where row.isEnabled != false {
      switch row.content {
      case let .windowFocus(command):
        guard command.meta.isEnabled else { continue }
        guard command.kind.isSupportedManually else { return .unsupported }

        append(.windowFocus(command.kind, metadata: command.meta), metadata: command.meta)
      case let .windowTiling(command):
        guard command.meta.isEnabled else { continue }

        append(.windowTiling(command), metadata: command.meta)
      case let .windowManagement(command):
        guard command.meta.isEnabled else { continue }
        guard command.kind.isValid else { return .unsupported }

        append(.windowManagement(command), metadata: command.meta)
      case let .windowTidy(command):
        guard command.meta.isEnabled else { continue }
        guard command.rules.allSatisfy(\.isValid) else { return .unsupported }

        append(.windowTidy(command), metadata: command.meta)
      case let .windowSystem(command):
        guard command.meta.isEnabled else { continue }

        append(.windowSystem(command), metadata: command.meta)
      case let .dismissNotification(metadata):
        if metadata.isEnabled { append(.dismissNotification(metadata), metadata: metadata) }
      case let .keyboardSequence(command):
        guard command.meta.isEnabled else { continue }
        guard command.isValid else { return .unsupported }

        append(.keyboardSequence(command), metadata: command.meta)
      case let .open(command):
        guard command.meta.isEnabled else { continue }
        let hasVariable = !command.path.utf8.contains(0) && (
          !Command.ContextVariable.referenced(in: command.path).isEmpty
            || variables.contains { command.path.contains("$" + $0) }
        )
        guard command.literalURL != nil || hasVariable,
              command.application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true
        else { return .unsupported }

        append(.open(command), metadata: command.meta)
      case let .application(command):
        guard command.meta.isEnabled else { continue }
        guard command.supportsManualExecution else { return .unsupported }

        append(.application(command), metadata: command.meta)
      case let .appFocus(command):
        guard command.meta.isEnabled else { continue }
        guard command.isValid else { return .unsupported }

        append(.appFocus(command), metadata: command.meta)
      case let .workspace(workspace, metadata):
        guard metadata.isEnabled else { continue }
        guard workspace.supportsManualActivation else { return .unsupported }

        append(.workspace(workspace, metadata: metadata), metadata: metadata)
      case let .assignWorkspace(workspaceID, metadata):
        guard metadata.isEnabled else { continue }
        guard assignableWorkspaces.contains(workspaceID) else { return .unsupported }

        append(.assignWorkspace(workspaceID: workspaceID, metadata: metadata), metadata: metadata)
      case let .moveWorkspace(workspace, metadata):
        guard metadata.isEnabled else { continue }
        guard workspace.supportsManualActivation else { return .unsupported }

        append(.moveWorkspace(workspace, metadata: metadata), metadata: metadata)
      case let .previousWorkspace(metadata):
        if metadata.isEnabled { append(.previousWorkspace(metadata), metadata: metadata) }
      case let .text(command):
        guard case .insertText(let insertion) = command.kind, insertion.meta.isEnabled else { continue }
        guard insertion.isValid else { return .unsupported }

        if !insertion.input.isEmpty { append(.text(insertion), metadata: insertion.meta) }
      case let .shortcut(command):
        guard command.meta.isEnabled else { continue }
        guard command.isValid else { return .unsupported }

        append(.shortcut(command), metadata: command.meta)
      case let .runWorkflow(command):
        guard command.meta.isEnabled else { continue }
        guard command.isValid, let child = resolveChild(command.workflowID, &variables) else { return .unsupported }

        append(.runWorkflow(command, steps: child), metadata: command.meta)
      case .unsupported, .invalid:
        return .unsupported
      }
    }
    return .steps(steps)
  }
}

extension Workspaces.SavedWorkspace {
  var supportsManualActivation: Bool {
    let modifiers: Set<String> = ["$", "^", "~", "@", "r$", "r^", "r~", "r@", "fn", "⇪"]
    return !id.isEmpty && id.utf8.count <= 2048 && !id.utf8.contains(0) && applications.count <= 64
      && applications.allSatisfy {
        $0.bundleIdentifier.utf8.count <= 255 && Command.Open.isBundleIdentifier($0.bundleIdentifier)
      }
      && Set(applications.map(\.bundleIdentifier)).count == applications.count
      && appToggleModifiers.count <= modifiers.count && appToggleModifiers.allSatisfy(modifiers.contains)
      && (!defaultForDynamicWorkspace || applications.isEmpty)
  }
}
