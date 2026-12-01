import AppKit
import ApplicationServices
import Commands
import Configuration
import OSLog
import ServiceIPC
import WindowFeature
import WorkflowRuntime

@MainActor
final class ServiceRunner {
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WorkflowRun")
  private let scheduler: WorkflowRuntime.Scheduler<Command.WindowFocus, Bool>
  private var isRunning = false

  init() {
    let focus = Window.Spatial.Focus()
    scheduler = WorkflowRuntime.Scheduler(executor: .init(failurePolicy: { _, _, _ in .abort }) { _, request, context in
      let frontmost = NSWorkspace.shared.frontmostApplication
      switch request.origin {
      case let .applicationTrigger(bundleID, _) where frontmost?.bundleIdentifier != bundleID:
        return .init(context: context, output: "")
      case let .keyboardTrigger(pid) where frontmost?.processIdentifier != pid:
        return .init(context: context, output: "")
      default: break
      }
      let changed = try await focus.cycleWindowStack()
      return .init(snapshot: changed, output: "")
    })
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
    case let .windowStack(command): return try await execute(command, id: id, lane: lane, origin: origin)
    }
  }

  func run(_ id: ServiceIPC.CommandID) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    switch id {
    case .cycleWindowStack:
      return try await execute(.init(kind: .cycleWindowStack), id: id.rawValue, lane: .serial, direct: true)
    }
  }

  private func execute(
    _ command: Command.WindowFocus?, id: String, lane: WorkflowRuntime.Lane,
    origin: WorkflowRuntime.Origin = .manual, direct: Bool = false,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard !isRunning else { throw direct ? .commandBusy : .workflowBusy }
    guard let command else { return .noOp }
    guard AXIsProcessTrusted() else { throw .accessibilityRequired }
    isRunning = true
    defer { isRunning = false }

    let request = WorkflowRuntime.Request(
      workflowID: id, origin: origin, steps: [.init(metadata: command.meta, payload: command)],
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
