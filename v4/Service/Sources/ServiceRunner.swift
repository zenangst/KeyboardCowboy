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
      if case let .applicationTrigger(bundleID, _) = request.origin,
         NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleID {
        return .init(context: context, output: "")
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
    return try await execute(try command(in: workflow), id: id, lane: lane, origin: origin)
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

  private func command(
    in workflow: ConfigurationDocument.Workflow,
  ) throws(ServiceIPC.Failure) -> Command.WindowFocus? {
    var enabled: [Command.WindowFocus] = []
    for row in workflow.commands where row.isEnabled != false {
      guard case let .windowFocus(command) = row.content else { throw .unsupportedWorkflow }
      if command.meta.isEnabled { enabled.append(command) }
    }
    guard let command = enabled.first else { return nil }
    guard enabled.count == 1, command.kind == .cycleWindowStack else { throw .unsupportedWorkflow }
    return command
  }
}
