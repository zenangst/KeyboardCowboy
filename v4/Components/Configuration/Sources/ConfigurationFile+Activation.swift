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

    fileprivate var signature: Signature {
      .init(keyCode: chord.keyCode, modifiers: Set(chord.modifiers))
    }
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
      keyboardActivations: keyboardActivations(),
    )
  }

  /// Find unambiguous explicit chords in saved order. The caller must also enforce approval.
  func keyboardActivations() -> [KeyboardActivation] {
    var candidates: [KeyboardActivation] = []
    for configuration in configurations where configuration.userModes == nil {
      for group in configuration.groups where group.isEnabled && group.rule == nil && group.userModes == nil {
        for workflow in group.workflows where workflow.isEnabled && !workflow.id.isEmpty {
          guard let chord = workflow.keyboardActivation, chord.keyCode < 128,
                chord.modifiers.contains(where: { $0 != .shift }),
                Set(chord.modifiers).count == chord.modifiers.count,
                chord.bundleIdentifier.map(Self.isExactBundleID) ?? true,
                workflow.executionSupport.supportsKeyboardActivation else { continue }

          candidates.append(.init(workflowID: workflow.id, chord: chord))
        }
      }
    }
    let counts = workflowIDCounts
    let scopeCounts = candidates.reduce(into: [KeyboardActivation.Signature: [String?: Int]]()) {
      $0[$1.signature, default: [:]][$1.chord.bundleIdentifier, default: 0] += 1
    }
    return candidates.compactMap { candidate in
      let scope = candidate.chord.bundleIdentifier
      guard let scopes = scopeCounts[candidate.signature], scopes[scope] == 1,
            counts[candidate.workflowID] == 1 else { return nil }

      var route = candidate
      if scope == nil {
        // A conflicting app-specific claim must not fall back to the global workflow.
        route.excludedBundleIdentifiers = Set(scopes.keys.compactMap { $0 })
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
