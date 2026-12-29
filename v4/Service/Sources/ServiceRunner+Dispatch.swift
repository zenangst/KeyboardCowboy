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

extension ServiceRunner.Dispatcher {
  func dispatch(
    _ step: Step, _ request: Request, _ context: Context,
    _ runChild: WorkflowRuntime.Executor<ServiceRunner.Action, ServiceRunner.RunState>.RunChild,
  ) async throws -> Result {
    var state = context.snapshot
    try checkCopy(step, request, state)
    guard try await ready(step, request, state) else { return .init(context: context, output: "") }

    let frontmost = frontmostApplication()
    if case .applicationTrigger = request.origin, state.activationIsCurrent?() != true {
      return .init(context: context, output: "")
    }
    if let target = state.keyboardTarget, !target.matches(frontmost) {
      throw ServiceRunner.RunFailure.keyboardTargetChanged
    }
    if let approval = state.shellResultApproval { _ = try approval.authorizedSource() }
    if let recordAction {
      recordAction(step.payload)
      state.changed = true
      state.lastStepChanged = true
      return .init(snapshot: state, output: "")
    }
    if case let .runWorkflow(id, steps) = step.payload {
      let child = WorkflowRuntime.Request(workflowID: id, origin: request.origin, steps: steps)
      do {
        let result = try await runChild(child, .shared(context))
        return .init(context: result.context, output: "")
      } catch let failure as WorkflowRuntime.SharedChildFailure<ServiceRunner.RunState> {
        runLog
          .error(
            """
            Child stopped at \(failure.failedStepID, privacy: .private) after \(failure.completedStepIDs.count) \
            completed steps
            """,
          )
        throw failure
      }
    }
    let input = Input(step: step, request: request, context: context, frontmost: frontmost)
    return try await perform(input)
  }

  private func checkCopy(_ step: Step, _ request: Request, _ state: ServiceRunner.RunState) throws {
    guard case let .literalInlineShell(approval) = request.steps.first?.payload,
          let handoff = approval.review.copyHandoff else { return }

    try Task.checkCancellation()
    guard state.handoffIsCurrent?() == true,
          handoff.layout.isCurrent else { throw ServiceRunner.RunFailure.staleConfiguration }
    guard canPost(),
          step.metadata.id == handoff.start.meta.id || state.lastStepChanged
    else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

    // The helper launches recheck consent in the dispatcher. Check it before Copy too.
    if step.metadata.id == handoff.copy.meta.id { _ = try approval.approvedSource() }
  }

  private func ready(_ step: Step, _ request: Request, _ state: ServiceRunner.RunState) async throws -> Bool {
    if let isCurrent = state.handoffIsCurrent {
      if step.metadata.id != request.steps.first?.metadata.id, case .keyboardSequence = step.payload {
        guard state.lastStepChanged else { return false }

        if let check = state.checkSelectionSearch {
          guard !secureInput(), try await check(true), hasAccessibility(), canPost(),
                !secureInput() else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
        }

        // v3's command runner pauses between keyboard rows even in the concurrent lane.
        if state.concurrentHandoff, case .keyboardSequence = request.steps.first?.payload {
          try await Task.sleep(for: .milliseconds(1))
        }
        try await state.verifyTextFocus?()
      }
      try Task.checkCancellation()
      guard isCurrent() else { throw ServiceRunner.RunFailure.staleConfiguration }
    }
    return true
  }

  func complete(_ step: Step, state: ServiceRunner.RunState, changed: Bool, output: String = "") -> Result {
    var state = state
    // A missing path is not a failed pick. Require at least one successful menu before the final key.
    if !changed {
      switch step.payload {
      case .menuBar, .originalMenuBar: runLog.debug("Menu item unavailable")
      default: break
      }
    }
    state.lastStepChanged = changed || (state.checkSelectionSearch != nil && state.changed)
    state.changed = state.changed || changed
    return .init(snapshot: state, output: output)
  }
}
