import ApplicationServices
import Commands
import Configuration
import OSLog
import ServiceIPC
import WindowFeature
import WorkflowRuntime

@MainActor
final class SavedWorkflowRunner {
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WorkflowRun")
  private let scheduler: WorkflowRuntime.Scheduler<Command.WindowFocus, Bool>
  private var isRunning = false

  init() {
    let focus = Window.Spatial.Focus()
    scheduler = WorkflowRuntime.Scheduler(executor: .init(failurePolicy: { _, _, _ in .abort }) { _, _, _ in
      let changed = try await focus.cycleWindowStack()
      return .init(snapshot: changed, output: "")
    })
  }

  func run(
    _ id: String, in configuration: ConfigurationDocument?, reloadFailed: Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.WorkflowRun {
    guard let configuration else { throw .noConfigurationSnapshot }
    guard !reloadFailed else { throw .staleConfiguration }
    guard let file = configuration.file, !file.requiresActivationReview else { throw .activationReviewRequired }

    let matches = file.configurations.flatMap(\.groups).flatMap { group in
      group.workflows.filter { $0.id == id }.map { (group.isEnabled, $0) }
    }
    guard let (groupEnabled, workflow) = matches.first else { throw .workflowNotFound }
    guard matches.count == 1 else { throw .ambiguousWorkflowID }
    guard groupEnabled && workflow.isEnabled else { throw .workflowDisabled }
    guard !isRunning else { throw .workflowBusy }

    guard let command = try command(in: workflow) else { return .noOp }
    guard AXIsProcessTrusted() else { throw .accessibilityRequired }
    isRunning = true
    defer { isRunning = false }

    let request = WorkflowRuntime.Request(
      workflowID: workflow.id, origin: .manual, steps: [.init(metadata: command.meta, payload: command)],
    )
    do {
      let lane: WorkflowRuntime.Lane = workflow.execution == "concurrent" ? .concurrent : .serial
      let result = try await scheduler.start(request, from: .init(snapshot: false), lane: lane).value
      return result.context.snapshot ? .succeeded : .noOp
    } catch {
      log.error("Workflow execution failed: \(String(describing: error), privacy: .private)")
      throw .workflowFailed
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
