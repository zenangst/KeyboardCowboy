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
  func text(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let context = input.context
    let frontmost = input.frontmost
    var state = input.context.snapshot
    let changed: Bool
    switch step.payload {
    case let .searchFieldText(text):
      guard state.lastStepChanged, let before = state.searchFocus, let target = state.keyboardTarget,
            canPost(), hasAccessibility(), state.handoffIsCurrent?() == true
      else { return .init(
        context: context,
        output: "",
      ) }

      let transferSelection = state.concurrentHandoff
      state.searchFocus = try await accessibility
        .withApplication(processIdentifier: target.application.processIdentifier) { session in
          func current() -> Bool {
            target.matches(NSWorkspace.shared.frontmostApplication) && ServiceRunner.searchAccessIsCurrent()
          }
          guard current() else { return nil }

          if transferSelection { return try session.transferSelectionToSearch(after: before, isCurrent: current) }
          return try session.writeSearchText(text, after: before, isCurrent: current)
        }
      changed = state.searchFocus != nil && !Task.isCancelled && state.handoffIsCurrent?() == true &&
        target.matches(frontmostApplication()) && hasAccessibility() && canPost() && !secureInput()
    case let .text(insertion):
      let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
      let resolved = try ServiceWorkflowValues.resolve(insertion, variables: variables)
      let keyboard = if case .keyboardTrigger = request.origin { true } else { false }
      changed = try await HostInput.insertText(
        resolved,
        to: frontmost,
        using: poster,
        layouts: layouts,
        requireTextFocus: keyboard,
      ) {
        state.verifyTextFocus = $0
      }
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed)
  }

  func shortcut(_ input: Input) async throws -> Result {
    let step = input.step
    var state = input.context.snapshot
    let changed: Bool
    var output = ""
    switch step.payload {
    case let .keyboardShortcut(approval):
      try Task.checkCancellation()
      guard let id = approval.review.shortcutID, approval.review.shortcutLayout?.isCurrent == true,
            !secureInput(), hasAccessibility(), state.handoffIsCurrent?() == true,
            state.keyboardTarget?.matches(frontmostApplication()) == true,
            InlineShellApproval.isApproved(approval.review, at: approval.location)
      else { throw ServiceRunner.RunFailure.staleConfiguration }

      let stdout = try await runKeyboardShortcut(id)
      output = ServiceWorkflowValues.shortcutOutput(name: step.metadata.name, stdout: stdout)
      changed = true
    case let .shortcut(id, captureOutput):
      if captureOutput {
        state.commandOutput = try await shortcuts.runCapturingStdout(
          id.uuidString,
          cancellation: .checkBeforeLaunch,
        )
      } else {
        let stdout = try await shortcuts.run(id.uuidString, cancellation: .checkBeforeLaunch)
        output = ServiceWorkflowValues.shortcutOutput(name: step.metadata.name, stdout: stdout)
      }
      changed = true
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed, output: output)
  }

  func validateAppleScript(_ state: ServiceRunner.RunState, approval: ApprovedInlineShell? = nil) throws {
    try Task.checkCancellation()
    try state.validateRun()
    guard appleScriptAllowed() else { throw ServiceIPC.Failure.appleScriptHostApprovalRequired }
    guard state.handoffIsCurrent?() != false else { throw ServiceRunner.RunFailure.staleConfiguration }
    guard state.activationIsCurrent?() != false else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

    if let target = state.keyboardTarget {
      guard target.matches(frontmostApplication()), !secureInput(), hasAccessibility()
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
    }
    if let review = approval?.review, let binding = review.binding {
      guard let app = state.keyboardTarget?.application, let bundle = app.bundleIdentifier,
            binding.matchesScope(bundle), review.shortcutLayout?.isCurrent == true,
            !review.requiresPinnedKeyboardTarget || state.handoffIsCurrent != nil
      else { throw ServiceRunner.RunFailure.staleConfiguration }
    }
    try validateReviewedApplication(state, approval: approval)
  }

  func appleScript(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let state = input.context.snapshot
    let consumers = input.dependentScriptOutput
    let output: String
    guard case let .appleScript(command, approval) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    // A fresh dispatcher avoids reusing compiled source when saved steps share an ID or the file changes.
    let dispatcher = makeScriptDispatcher()
    try validateAppleScript(state, approval: approval)
    if let approval {
      if let snapshot = approval.review.compiledAppleScript {
        switch (request.origin, approval.review.binding) {
        case (.manual, nil), (.keyboardTrigger, .some): break
        default: throw ServiceIPC.Failure.unsupportedWorkflow
        }
        _ = try approvedAppleScript(approval)
        let result = try await dispatcher.executeReviewedAppleScriptFile(snapshot)
        try input.validateScriptOutput(result, usedBy: consumers)
        output = ServiceWorkflowValues.scriptOutput(command.meta, output: result)
      } else {
        guard case .keyboardTrigger = request.origin else { throw ServiceIPC.Failure.unsupportedWorkflow }

        let result = try await dispatcher.executeReviewedAppleScript(id: command.id) {
          try validateReviewedApplication(state, approval: approval)
          return try approvedAppleScript(approval)
        }
        try input.validateScriptOutput(result, usedBy: consumers)
        output = ServiceWorkflowValues.scriptOutput(command.meta, output: result)
      }
    } else {
      output = try await ServiceWorkflowValues.runAppleScript(command, using: dispatcher) { result in
        try input.validateScriptOutput(result, usedBy: consumers)
      }
    }
    try validateAppleScript(state, approval: approval)
    if let approval { _ = try approvedAppleScript(approval) }
    return complete(step, state: state, changed: true, output: output)
  }

  private func validateReviewedApplication(
    _ state: ServiceRunner.RunState, approval: ApprovedInlineShell?,
  ) throws {
    guard let command = approval?.review.binding?.applicationScript?.application else { return }
    guard let process = state.reviewedAppProcess,
          modeHost.applicationInventory.matchesSavedApplication(command, candidate: process) else {
      throw ServiceRunner.RunFailure.keyboardTargetChanged
    }
  }

  private func approvedAppleScript(_ approval: ApprovedInlineShell) throws -> String {
    do throws(ServiceIPC.Failure) {
      return try approval.approvedSource()
    } catch { throw InlineShellLaunchFailure.authorization(error) }
  }

  func inlineJXA(_ input: Input) async throws -> Result {
    guard case .manual = input.request.origin, case let .inlineJXA(approval) = input.step.payload,
          approval.review.isInlineJXA, approval.review.binding == nil
    else { throw ServiceIPC.Failure.unsupportedWorkflow }

    let state = input.context.snapshot
    let consumers = input.dependentScriptOutput
    try state.validateRun()
    let result: String?
    do {
      result = try await makeScriptDispatcher().executeReviewedInlineJXA(dependentOutput: !consumers.isEmpty) {
        do throws(ServiceIPC.Failure) {
          return try approval.approvedSource()
        } catch { throw InlineShellLaunchFailure.authorization(error) }
      }
    } catch let failure as InlineShellLaunchFailure {
      throw failure
    } catch {
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      throw InlineShellLaunchFailure.dispatch
    }
    try state.validateRun()
    _ = try approval.approvedSource()
    try input.validateScriptOutput(result, usedBy: consumers)
    return complete(input.step, state: state, changed: true, output: ServiceWorkflowValues.scriptOutput(
      input.step.metadata, output: result,
    ))
  }

  func shell(_ input: Input) async throws -> Result {
    let step = input.step
    let state = input.context.snapshot
    let consumers = input.dependentScriptOutput
    guard case let .literalInlineShell(approval) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    switch (input.request.origin, approval.review.binding) {
    case (.manual, nil), (.keyboardTrigger, .some): break
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }

    let references = step.payload.contextReferences
    let validateLaunch: @MainActor @Sendable () throws -> Void = {
      try validateShellLaunch(state, approval: approval, references: references)
    }
    try validateLaunch()
    _ = try approval.authorizedSource()
    if case .keyboardTrigger = input.request.origin, approval.review.executableShellArguments != nil,
       approval.review.copyHandoff == nil, let target = state.keyboardTarget {
      guard approval.review.shortcutLayout != nil else { throw ServiceRunner.RunFailure.staleConfiguration }

      try await previousWindowFocus.captureOutgoingWindow(from: target) {
        try validateLaunch()
        _ = try approval.authorizedSource()
      }
    }
    let result = try await dispatchShell(
      approval, input: input, dependentOutput: !consumers.isEmpty, validateLaunch: validateLaunch,
    )
    try validateLaunch()
    _ = try approval.authorizedSource()
    try input.validateScriptOutput(result, usedBy: consumers)
    let output = step.metadata.notification == nil ? result ?? "" : ServiceWorkflowValues.scriptOutput(
      step.metadata,
      output: result,
    )
    var completed = state
    if !consumers.isEmpty { completed.shellResultApproval = approval }
    return complete(step, state: completed, changed: true, output: output)
  }

  private func validateShellLaunch(
    _ state: ServiceRunner.RunState, approval: ApprovedInlineShell, references: Set<Command.ContextVariable>,
  ) throws {
    try Task.checkCancellation()
    try state.validateRun()
    let frontmost = frontmostApplication()
    if let binding = approval.review.binding {
      guard state.keyboardTarget?.matches(frontmost) == true, let bundle = frontmost?.bundleIdentifier,
            binding.matchesScope(bundle) else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
      guard !secureInput(), hasAccessibility(), approval.review.shortcutLayout?.isCurrent != false,
            state.handoffIsCurrent?() != false else { throw ServiceRunner.RunFailure.staleConfiguration }
    }
    if approval.review.requiresPinnedKeyboardTarget {
      guard approval.review.shortcutLayout?.isCurrent == true, state.handoffIsCurrent?() == true
      else { throw ServiceRunner.RunFailure.staleConfiguration }
    }
    if let handoff = approval.review.copyHandoff {
      guard handoff.layout.isCurrent, canPost() else { throw ServiceRunner.RunFailure.staleConfiguration }
    }
    if references.contains(where: \.usesAccessibility) {
      guard state.shellContextTarget?.matches(frontmost) == true, hasAccessibility(),
            !references.contains(.selectedText) || !secureInput()
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
    }
  }

  private func dispatchShell(
    _ approval: ApprovedInlineShell, input: Input, dependentOutput: Bool,
    validateLaunch: @escaping @MainActor @Sendable () throws -> Void,
  ) async throws -> String? {
    let step = input.step
    if let handoff = approval.review.copyHandoff, let name = handoff.start.meta.variableName {
      var arguments = handoff.arguments
      let first = step.metadata.id == handoff.start.meta.id
      if !first {
        guard step.metadata.id == handoff.finish.meta.id,
              let count = input.context.variables[name] else { throw ServiceIPC.Failure.workflowFailed }

        arguments[arguments.count - 1] = count
      }
      let result = try await makeScriptDispatcher().executeApprovedInlineShell(
        approval,
        environment: [:],
        arguments: arguments,
        dependentOutput: first || dependentOutput,
        validateLaunch: validateLaunch,
      )
      if first, result?.wholeMatch(of: /[0-9]{1,20}/) == nil { throw ServiceIPC.Failure.workflowFailed }
      return result
    }
    return try await makeScriptDispatcher().executeApprovedInlineShell(
      approval,
      environment: ServiceWorkflowContext.shellEnvironment(
        input.context.snapshot.contextVariables,
        source: approval.review.source,
      ),
      dependentOutput: dependentOutput,
      validateLaunch: validateLaunch,
    )
  }
}
