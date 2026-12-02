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
    }

    public let runnableWorkflows: [Workflow]
    public let legacyTriggerWorkflows: [Workflow]
    public let applicationActivation: ApplicationActivation?
    public let keyboardActivations: [KeyboardActivation]
  }

  struct ApplicationActivation: Sendable {
    public let workflowID: String
    public let bundleIdentifier: String
  }

  struct KeyboardActivation: Sendable {
    public let workflowID: String
    public let chord: ConfigurationDocument.Workflow.KeyboardActivation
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
             workflow.executionSupport.isRunnable {
            runnable.append(row)
          }
          if workflow.trigger != nil || workflow.keyboardShortcuts != nil {
            legacy.append(row)
          }
        }
      }
    }
    let activation = applicationActivation()
    return ActivationReview(
      runnableWorkflows: runnable, legacyTriggerWorkflows: legacy,
      applicationActivation: activation.flatMap { candidate in
        runnable.contains(where: { $0.id == candidate.workflowID }) ? candidate : nil
      },
      keyboardActivations: resolveKeyboardActivations(keyboardCandidates(), activeModeID: nil, preview: true),
    )
  }

  /// Find unambiguous explicit chords in saved order. The caller must also enforce approval.
  func keyboardActivations(activeModeID: String? = nil) -> [KeyboardActivation] {
    resolveKeyboardActivations(keyboardCandidates(), activeModeID: activeModeID)
  }

  /// Includes declared modes with conflicting chords so selecting them still fails closed.
  var keyboardModeIDs: Set<String> { Set(keyboardCandidates().compactMap(\.chord.modeID)) }

  private func keyboardCandidates() -> [KeyboardActivation] {
    var candidates: [KeyboardActivation] = []
    for configuration in configurations where configuration.userModes == nil {
      for group in configuration.groups where group.isEnabled && group.rule == nil && group.userModes == nil {
        for workflow in group.workflows where workflow.isEnabled && !workflow.id.isEmpty {
          guard workflow.keyboardActivation == nil || workflow.keyboardModeActivation == nil,
                let chord = workflow.keyboardActivation ?? workflow.keyboardModeActivation,
                (chord.modeID != nil) == (workflow.keyboardModeActivation != nil),
                chord.keyCode < 128,
                chord.modifiers.contains(where: { $0 != .shift }),
                Set(chord.modifiers).count == chord.modifiers.count,
                chord.bundleIdentifier.map(Self.isExactBundleID) ?? true,
                chord.modeID.map(Self.isModeID) ?? true,
                workflow.executionSupport.supportsKeyboardActivation else { continue }

          candidates.append(.init(workflowID: workflow.id, chord: chord))
        }
      }
    }
    return candidates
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

      return steps.allSatisfy { step in
        guard case .windowFocus(let kind, _) = step else { return false }

        return kind.cycleAction != nil
      }
    }

    fileprivate var supportsApplicationActivation: Bool {
      guard case .steps(let steps) = self, steps.count == 1 else { return false }

      return supportsKeyboardActivation
    }
  }

  enum ExecutionStep: Sendable {
    case windowFocus(Command.WindowFocus.Kind, metadata: Command.Metadata)
    case windowTiling(Command.WindowTiling)
    case windowManagement(Command.WindowManagement)
    case windowTidy(Command.WindowTidy)
    case windowSystem(Command.WindowSystem)
    case keyboardSequence(Command.KeyboardSequence)
    case open(Command.Open)
    case application(Command.Application)
    case text(Command.Text.Insertion)
    case shortcut(Command.Shortcut)
  }

  var executionSupport: ExecutionSupport {
    var steps: [ExecutionStep] = []
    for row in commands where row.isEnabled != false {
      switch row.content {
      case let .windowFocus(command):
        guard command.meta.isEnabled else { continue }
        guard command.kind.isSupportedManually else { return .unsupported }

        steps.append(.windowFocus(command.kind, metadata: command.meta))
      case let .windowTiling(command):
        guard command.meta.isEnabled else { continue }

        steps.append(.windowTiling(command))
      case let .windowManagement(command):
        guard command.meta.isEnabled else { continue }
        guard command.kind.isValid else { return .unsupported }

        steps.append(.windowManagement(command))
      case let .windowTidy(command):
        guard command.meta.isEnabled else { continue }
        guard command.rules.allSatisfy(\.isValid) else { return .unsupported }

        steps.append(.windowTidy(command))
      case let .windowSystem(command):
        guard command.meta.isEnabled else { continue }

        steps.append(.windowSystem(command))
      case let .keyboardSequence(command):
        guard command.meta.isEnabled else { continue }
        guard command.isValid else { return .unsupported }

        steps.append(.keyboardSequence(command))
      case let .open(command):
        guard command.meta.isEnabled else { continue }
        guard command.literalURL != nil,
              command.application.map({ Command.Open.isBundleIdentifier($0.bundleIdentifier) }) ?? true
        else { return .unsupported }

        steps.append(.open(command))
      case let .application(command):
        guard command.meta.isEnabled else { continue }
        guard command.supportsManualExecution else { return .unsupported }

        steps.append(.application(command))
      case let .text(command):
        guard case .insertText(let insertion) = command.kind, insertion.meta.isEnabled else { continue }
        guard insertion.isValid else { return .unsupported }

        if !insertion.input.isEmpty { steps.append(.text(insertion)) }
      case let .shortcut(command):
        guard command.meta.isEnabled else { continue }
        guard command.isValid else { return .unsupported }

        steps.append(.shortcut(command))
      case .unsupported, .invalid:
        return .unsupported
      }
    }
    return .steps(steps)
  }
}
