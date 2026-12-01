import AppKit
import ApplicationServices
import Commands
import Configuration
import HostInput
import MachPortSystem
import OSLog
import ServiceIPC
import WindowFeature
import WorkflowRuntime

@MainActor
final class ServiceRunner {
  private enum Action: Sendable {
    case focus(Command.WindowFocus.CycleAction), fill, keyboardSequence(Command.KeyboardSequence)
  }

  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WorkflowRun")
  private let scheduler: WorkflowRuntime.Scheduler<Action, Bool>
  private var isRunning = false

  init() {
    let focus = Window.Spatial.Focus()
    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
    )
    scheduler = WorkflowRuntime.Scheduler(executor: .init(failurePolicy: { _, _, _ in .abort }) { step, request, context in
      let frontmost = NSWorkspace.shared.frontmostApplication
      switch request.origin {
      case let .applicationTrigger(bundleID, _) where frontmost?.bundleIdentifier != bundleID:
        return .init(context: context, output: "")
      case let .keyboardTrigger(pid) where frontmost?.processIdentifier != pid:
        return .init(context: context, output: "")
      default: break
      }
      let changed = switch step.payload {
      case .focus(.nextInStack): try await focus.cycleWindowStack(.next)
      case .focus(.previousInStack): try await focus.cycleWindowStack(.previous)
      case .focus(.nextInSpace): try await focus.cycleInCurrentSpace(.next)
      case .focus(.previousInSpace): try await focus.cycleInCurrentSpace(.previous)
      case .fill: try await Self.fillWindow(in: frontmost)
      case .keyboardSequence(let sequence):
        try await HostInput.postKeyboardSequence(sequence, to: frontmost, using: poster)
      }
      return .init(snapshot: changed, output: "")
    })
  }

  private static func fillWindow(in application: NSRunningApplication?) async throws -> Bool {
    let screens = NSScreen.screens
    guard let application, let primary = screens.first else { return false }

    func ax(_ frame: CGRect) -> CGRect {
      CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
    let displays = screens.map { WindowManagement.Display(bounds: ax($0.frame), visibleBounds: ax($0.visibleFrame)) }
    guard let frame = try await WindowManagement.fillFocusedWindow(in: application.processIdentifier, displays: displays)
    else { return false }

    return frame.original != frame.observed
  }

  func run(
    _ id: String, in configuration: ConfigurationDocument?, reloadFailed: Bool, origin: WorkflowRuntime.Origin = .manual,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard let configuration else { throw .noConfigurationSnapshot }
    guard !reloadFailed else { throw .staleConfiguration }
    guard let file = configuration.file, !file.requiresActivationReview else { throw .activationReviewRequired }

    let matches = file.configurations.flatMap(\.groups).flatMap { group in
      group.workflows.filter { $0.id == id }.map { (group.isEnabled, $0) }
    }
    guard let (groupEnabled, workflow) = matches.first else { throw .workflowNotFound }
    guard matches.count == 1 else { throw .ambiguousWorkflowID }
    guard groupEnabled && workflow.isEnabled else { throw .workflowDisabled }

    let lane: WorkflowRuntime.Lane = workflow.execution == "concurrent" ? .concurrent : .serial
    switch workflow.executionSupport {
    case .unsupported: throw .unsupportedWorkflow
    case .noOp: return try await execute(nil, id: id, lane: lane, origin: origin)
    case .windowFocus(let action, let metadata):
      return try await execute(.init(metadata: metadata, payload: .focus(action)), id: id, lane: lane, origin: origin)
    case .windowFill(let metadata):
      return try await execute(.init(metadata: metadata, payload: .fill), id: id, lane: lane, origin: origin)
    case .keyboardSequence(let sequence):
      guard CGPreflightPostEventAccess() else { throw .accessibilityRequired }

      return try await execute(.init(metadata: sequence.meta, payload: .keyboardSequence(sequence)),
                               id: id, lane: lane, origin: origin)
    }
  }

  func run(_ id: ServiceIPC.CommandID) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let action: Action = switch id {
    case .nextWindowInStack: .focus(.nextInStack)
    case .previousWindowInStack: .focus(.previousInStack)
    case .nextWindowInSpace: .focus(.nextInSpace)
    case .previousWindowInSpace: .focus(.previousInSpace)
    case .fillWindow: .fill
    }
    return try await execute(.init(metadata: .init(), payload: action), id: id.rawValue, lane: .serial, direct: true)
  }

  private func execute(
    _ step: WorkflowRuntime.Step<Action>?, id: String, lane: WorkflowRuntime.Lane,
    origin: WorkflowRuntime.Origin = .manual, direct: Bool = false,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard !isRunning else { throw direct ? .commandBusy : .workflowBusy }
    guard let step else { return .noOp }
    guard AXIsProcessTrusted() else { throw .accessibilityRequired }

    isRunning = true
    defer { isRunning = false }

    let request = WorkflowRuntime.Request(
      workflowID: id, origin: origin, steps: [step],
    )
    do {
      let result = try await scheduler.start(request, from: .init(snapshot: false), lane: lane).value
      return result.context.snapshot ? .succeeded : .noOp
    } catch {
      log.error("Execution failed: \(String(describing: error), privacy: .private)")
      throw direct ? .commandFailed : .workflowFailed
    }
  }

  func stop() { scheduler.cancelAll() }
}
