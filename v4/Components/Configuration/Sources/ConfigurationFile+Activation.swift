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
    public let keyboardActivation: KeyboardActivation?
  }

  struct ApplicationActivation: Sendable {
    public let workflowID: String
    public let bundleIdentifier: String
  }

  struct KeyboardActivation: Sendable {
    public let workflowID: String
    public let chord: ConfigurationDocument.Workflow.KeyboardActivation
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
      keyboardActivation: keyboardActivation(),
    )
  }

  /// Find one supported explicit chord. The caller must also enforce approval.
  func keyboardActivation() -> KeyboardActivation? {
    var candidates: [KeyboardActivation] = []
    for configuration in configurations where configuration.userModes == nil {
      for group in configuration.groups where group.isEnabled && group.rule == nil && group.userModes == nil {
        for workflow in group.workflows where workflow.isEnabled && !workflow.id.isEmpty {
          guard let chord = workflow.keyboardActivation, chord.keyCode < 128,
                chord.modifiers.contains(where: { $0 != .shift }),
                Set(chord.modifiers).count == chord.modifiers.count,
                case .windowFocus = workflow.executionSupport else { continue }

          candidates.append(.init(workflowID: workflow.id, chord: chord))
        }
      }
    }
    guard candidates.count == 1, let rule = candidates.first,
          workflowIDCounts[rule.workflowID] == 1 else { return nil }

    return rule
  }

  /// Find the one eligible explicit rule. The caller must also enforce approval.
  func applicationActivation(excluding serviceID: String = Self.serviceBundleIdentifier) -> ApplicationActivation? {
    var candidates: [ApplicationActivation] = []
    for configuration in configurations where configuration.userModes == nil {
      for group in configuration.groups where group.isEnabled && group.rule == nil && group.userModes == nil {
        for workflow in group.workflows where workflow.isEnabled && !workflow.id.isEmpty {
          guard let bundleID = workflow.applicationActivationBundleID, bundleID != serviceID,
                Self.isExactBundleID(bundleID),
                case .windowFocus = workflow.executionSupport else { continue }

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
    case noOp, unsupported
    case windowFocus(Command.WindowFocus.CycleAction, metadata: Command.Metadata)
    case windowFill(metadata: Command.Metadata)
    case keyboardSequence(Command.KeyboardSequence)

    fileprivate var isRunnable: Bool {
      switch self {
      case .windowFocus, .windowFill, .keyboardSequence: true
      case .noOp, .unsupported: false
      }
    }
  }

  var executionSupport: ExecutionSupport {
    var supported: ExecutionSupport = .noOp
    for row in commands where row.isEnabled != false {
      switch row.content {
      case let .windowFocus(command):
        guard command.meta.isEnabled else { continue }
        guard case .noOp = supported, let action = command.kind.cycleAction else { return .unsupported }

        supported = .windowFocus(action, metadata: command.meta)
      case let .windowTiling(command):
        guard command.meta.isEnabled else { continue }
        guard case .noOp = supported else { return .unsupported }

        supported = .windowFill(metadata: command.meta)
      case let .keyboardSequence(command):
        guard command.meta.isEnabled else { continue }
        guard case .noOp = supported, command.isValid else { return .unsupported }

        supported = .keyboardSequence(command)
      case .unsupported, .invalid:
        return .unsupported
      }
    }
    return supported
  }
}
