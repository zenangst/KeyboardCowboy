import AppKit
import Commands
import Configuration
import WorkflowRuntime

extension ServiceRunner {
  func applicationFailureReporter(
    for origin: WorkflowRuntime.Origin,
  ) -> (@MainActor @Sendable (String, ApplicationOpenFailure) -> Void)? {
    if case .applicationTrigger = origin { return nil }
    guard reportApplicationFailure != nil else { return nil }

    return { [weak self] in self?.reportApplicationFailure?($0, $1) }
  }

  func reportUnavailableApplication(
    _ command: Command.Application, plan: WorkflowPlan, workflowID: String? = nil,
    failure: () -> ApplicationOpenFailure?,
  ) {
    let invocation = plan.invocation
    let app = command.application
    guard let report = applicationFailureReporter(for: invocation.origin),
          command.action == .open, !app.bundleIdentifier.isEmpty,
          app.path.isEmpty || (app.path.hasPrefix("/") && app.path.hasSuffix(".app")),
          !Task.isCancelled, (try? validate(plan.savedRun)) != nil else { return }

    if case let .keyboardTrigger(pid) = invocation.origin {
      guard !secureInput(), hasAccessibility(), canPost(),
            let current = frontmostApplication(), current.processIdentifier == pid,
            invocation.matchedApplication.map({ $0 == current }) ?? true, isApplicationRunning(current)
      else { return }
    }
    if let failure = failure() { report(workflowID ?? plan.workflow.id, failure) }
  }
}

extension ServiceRunner.Dispatcher {
  func savedOpenUnavailable(_ command: Command.Application) -> ApplicationOpenFailure? {
    if let failure = ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: false) { return failure }

    let registration = GuardedApplicationLaunch.Inventory(registrations: modeHost.registrations) { _ in [] }
    return registration.matchesSavedApplication(command) ? nil : .registration(command)
  }

  func opening<Value>(
    _ command: Command.Application, _ input: Input, _ open: () async throws -> Value,
  ) async throws -> Value {
    do {
      return try await open()
    } catch {
      report(ApplicationOpenFailure.launch(command, error: error), input)
      throw error
    }
  }

  func report(_ failure: @autoclosure () -> ApplicationOpenFailure?, _ input: Input) {
    let state = input.context.snapshot
    guard let report = state.reportApplicationFailure, !Task.isCancelled,
          (try? state.validateRun()) != nil, state.handoffIsCurrent?() ?? true else { return }

    if case .keyboardTrigger = input.request.origin {
      guard !secureInput(), hasAccessibility(), canPost(),
            state.keyboardTarget?.matches(frontmostApplication()) ?? true else { return }
    }
    if let failure = failure() { report(input.request.workflowID, failure) }
  }
}
