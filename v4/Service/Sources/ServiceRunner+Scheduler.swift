import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import FileSystem
import HostInput
import HostOpen
import KeyCodeSystem
import MachPortSystem
import MenuBarFeature
import OSLog
import ScriptingFeature
import ServiceIPC
import ShortcutsFeature
import Spaces
import SystemFeature
import WindowFeature
import WorkflowRuntime

extension ServiceRunner {
  static func makeScheduler(
    _ dispatcher: Dispatcher, present: @escaping @MainActor (String, SavedCommandNotification.Event) -> Bool,
    runLog: Logger,
  ) -> WorkflowRuntime.Scheduler<Action, RunState> {
    WorkflowRuntime.Scheduler(
      executor: .init(
        failurePolicy: { _, _, _ in .abort },
        dispatchingNested: notifying(using: present, dispatch: dispatcher.dispatch),
      ),
      onFinish: { id, diagnostics in
        switch diagnostics.terminalOutcome {
        case .completed: runLog.debug("Run \(id) completed")
        case .cancelled:
          RunDiagnostics.active?.record("scheduler cancelled")
          runLog.debug("Run \(id) cancelled")
        case .aborted: runLog.debug("Run \(id) aborted")
        case let .failed(stepID): runLog.debug("Run \(id) failed at \(stepID, privacy: .private)")
        }
      },
    )
  }

  private typealias DispatchStep = WorkflowRuntime.Executor<Action, RunState>.NestedDispatch

  private static func traced(_ dispatch: @escaping DispatchStep) -> DispatchStep {
    { step, request, context, runChild in
      guard let log = RunDiagnostics.active else { return try await dispatch(step, request, context, runChild) }

      let start = DispatchTime.now()
      let action = step.payload.diagnosticName
      log.record("dispatch action=\(action)", workflow: request.workflowID, step: step.metadata.id)
      do {
        let result = try await dispatch(step, request, context, runChild)
        log.record(
          "returned action=\(action) changed=\(result.snapshot.lastStepChanged)",
          step: step.metadata.id,
          since: start,
        )
        return result
      } catch {
        let reason = failureReason(error)
        log.record("failed action=\(action) reason=\(reason)", step: step.metadata.id, since: start)
        throw error
      }
    }
  }

  static func failureReason(_ error: Error) -> String {
    switch error {
    case is CancellationError: "cancelled"
    case let InlineShellLaunchFailure.authorization(failure): "authorization.\(failure.rawValue)"
    case InlineShellLaunchFailure.dispatch: "execution.shell"
    case RunFailure.keyboardTargetChanged: "targetChanged"
    case RunFailure.staleConfiguration: "staleConfiguration"
    case let failure as ServiceIPC.Failure: failure.rawValue
    default: effectFailureReason(error)
    }
  }

  private static func effectFailureReason(_ error: Error) -> String {
    switch error {
    case ApplicationSpaceOpen.Failure.windowNotFocused: "verification.windowNotFocused"
    case RunFailure.movedWindowNotFocused: "verification.movedWindowNotFocused"
    case let failure as HostOpen.LiteralError: "execution.\(failure)"
    case HostInput.StaticTextFailure.submittedUnconfirmed: "submittedUnconfirmed"
    case let failure as HostInput.GuardedTextFailure: failure.rawValue
    case let failure as Spaces.Navigator.Failure: spaceFailureReason(failure)
    case let failure as AccessibilitySystem.Failure: "accessibility.\(failure.rawAXStatus ?? 0)"
    default: String(describing: type(of: error))
    }
  }

  private static func spaceFailureReason(_ failure: Spaces.Navigator.Failure) -> String {
    switch failure {
    case .destinationNotReached, .windowMoveNotConfirmed, .dragDestinationNotReached, .dragGrabNotConfirmed:
      "verification.\(failure)"
    case .permissionRequired: "authorization.permissionRequired"
    default: String(describing: failure)
    }
  }

  private static func notifying(
    using present: @escaping @MainActor (String, SavedCommandNotification.Event) -> Bool,
    dispatch: @escaping DispatchStep,
  ) -> DispatchStep {
    traced { step, request, context, runChild in
      try context.snapshot.validateRun()
      let metadata = step.metadata
      guard metadata.notification != nil else { return try await dispatch(step, request, context, runChild) }

      if case .keyboardTrigger = request.origin, case .text = step.payload {
        let result = try await dispatch(step, request, context, runChild)
        try Task.checkCancellation()
        try context.snapshot.validateRun()
        if result.snapshot.lastStepChanged { _ = present(metadata.id, .success(metadata.name)) }
        return result
      }

      var showedRunning = false
      let pending = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(500))
        try context.snapshot.validateRun()
        showedRunning = present(metadata.id, .running)
      }
      defer { pending.cancel() }
      do {
        let result = try await dispatch(step, request, context, runChild)
        try Task.checkCancellation()
        try context.snapshot.validateRun()
        if requiresChange(step.payload), !result.snapshot.lastStepChanged {
          if showedRunning { _ = present(metadata.id, .dismiss) }
          return result
        }
        _ = present(metadata.id, .success(result.output.isEmpty ? metadata.name : result.output))
        return result
      } catch {
        if Task.isCancelled || error is CancellationError || (try? context.snapshot.validateRun()) == nil {
          if showedRunning { _ = present(metadata.id, .dismiss) }
        } else if case InlineShellLaunchFailure.dispatch = error {
          _ = present(metadata.id, .failure("Shell command failed"))
        } else {
          _ = present(metadata.id, .failure(error.localizedDescription))
        }
        throw error
      }
    }
  }

  private static func requiresChange(_ action: Action) -> Bool {
    switch action {
    case .menuBar, .originalMenuBar, .text: true
    default: false
    }
  }

  static func executeMenuBar(
    _ command: Command.MenuBar, origin: WorkflowRuntime.Origin, target: (pinned: Bool, original: NSRunningApplication?),
    runNamed: @MainActor () async throws -> Bool,
    runInOriginal: @MainActor (NSRunningApplication) async throws -> Bool,
  ) async throws -> Bool {
    guard origin == .manual else { throw ServiceIPC.Failure.unsupportedWorkflow }

    if command.application != nil, !target.pinned { return try await runNamed() }
    guard let originalFrontmostApplication = target.original else { return false }

    return try await runInOriginal(originalFrontmostApplication)
  }
}
