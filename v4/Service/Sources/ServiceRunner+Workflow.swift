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
  struct Invocation {
    let id: String
    let origin: WorkflowRuntime.Origin
    let activationIsCurrent: ApplicationActivation.TargetCheck?
    let editorSnapshot: (ConfigurationLocation, Data)?
    let cliLocation: ConfigurationLocation?
    let keyboardShell: (ConfigurationLocation, InlineShellApproval.Review)?
    let matchedApplication: NSRunningApplication?
    let matchedWindowID: CGWindowID?
    let inactiveGeneration: UUID?
  }

  struct WorkflowPlan {
    let invocation: Invocation
    let configuration: ConfigurationDocument
    let file: ConfigurationFile
    var workflow: ConfigurationDocument.Workflow
    var support: ConfigurationDocument.Workflow.ExecutionSupport
    var savedRun: SavedRun
    let companion: Command.Application?
    let fromOriginalBinding: Bool
    var isReplay = false
    var replayRecipient: NSRunningApplication?
    var workflowSession: UUID { savedRun.session }
    var fromEditor: Bool { invocation.editorSnapshot != nil }
    var keyboardPair: Bool {
      fromOriginalBinding && !isReplay && workflow.importedKeyboardRoute?.keyboardPairDigest != nil
    }

    var guardedPlayback: Bool {
      let route = workflow.importedKeyboardRoute
      return fromOriginalBinding && !isReplay &&
        (route?.isStandalonePlayback == true || route?.guardedSharedPlayback == true || route?.relocatedOpen != nil)
    }
  }

  func run(
    _ id: String,
    origin: WorkflowRuntime.Origin = .manual,
    activationIsCurrent: ApplicationActivation.TargetCheck? = nil,
    editorSnapshot: (ConfigurationLocation, Data)? = nil,
    cliLocation: ConfigurationLocation? = nil,
    keyboardShell: (ConfigurationLocation, InlineShellApproval.Review)? = nil,
    matchedApplication: NSRunningApplication? = nil,
    matchedWindowID: CGWindowID? = nil,
    inactiveGeneration: UUID? = nil,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let source = switch origin {
    case .manual: editorSnapshot == nil ? "manual" : "editor"
    case .keyboardTrigger: "keyboard"
    case .applicationTrigger: "application"
    }
    return try await RunDiagnostics.trace(source, workflow: id) { () async throws(ServiceIPC.Failure) in
      try await .init(self.runWorkflow(Invocation(
        id: id, origin: origin, activationIsCurrent: activationIsCurrent, editorSnapshot: editorSnapshot,
        cliLocation: cliLocation,
        keyboardShell: keyboardShell, matchedApplication: matchedApplication, matchedWindowID: matchedWindowID,
        inactiveGeneration: inactiveGeneration,
      )))
    }.outcome
  }

  private func runWorkflow(_ invocation: Invocation) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let origin = invocation.origin
    let id = invocation.id
    let editorSnapshot = invocation.editorSnapshot
    if origin == .manual, Task.isCancelled { throw .runCancelled }
    guard let workflowSession else { throw .workflowsPaused }
    guard let configuration else { throw .noConfigurationSnapshot }
    guard !configurationReloadFailed else { throw .staleConfiguration }

    var savedRun = SavedRun(session: workflowSession, revision: configurationRevision)

    let file = try validatedFile(configuration, editorSnapshot: editorSnapshot)
    let fromEditor = editorSnapshot != nil

    let workflow = try savedWorkflow(id, in: file, throughTrigger: origin != .manual)
    let support = file.executionSupport(for: workflow)
    let companion: Command.Application?
    if case let .applicationTrigger(bundle, context) = origin {
      guard let route = file.applicationActivation(), route.workflowID == id,
            route.bundleIdentifier == bundle, route.contexts.contains(context) else { throw .unsupportedWorkflow }

      companion = route.companion
      savedRun.activationIsCurrent = invocation.activationIsCurrent
    } else {
      companion = nil
    }
    if case let .keyboardTrigger(pid) = origin, let matchedApplication = invocation.matchedApplication {
      guard let current = frontmostApplication(), current == matchedApplication,
            matchedApplication.processIdentifier == pid, isApplicationRunning(matchedApplication) else { return .noOp }
    }
    let fromOriginalBinding = try originalBinding(workflow, invocation: invocation, file: file)
    if fromEditor, let blocker = support.editorRunBlocker { throw Self.failure(for: blocker) }
    var plan = WorkflowPlan(
      invocation: invocation, configuration: configuration, file: file, workflow: workflow, support: support,
      savedRun: savedRun, companion: companion, fromOriginalBinding: fromOriginalBinding,
    )
    try requireCurrentManualOptIn(&plan)
    if case .repeatLastWorkflow = support, let result = try await replay(&plan) { return result }
    return try await performWorkflow(plan)
  }

  private func validatedFile(
    _ configuration: ConfigurationDocument, editorSnapshot: (ConfigurationLocation, Data)?,
  ) throws(ServiceIPC.Failure) -> ConfigurationFile {
    if let (location, digest) = editorSnapshot {
      guard location.isDefault, location.snapshotDigest(for: configuration.source) == digest,
            (try? ConfigurationReader.read(from: location.url)) == configuration.source
      else { throw .configurationMismatch }
    }
    guard let file = configuration.file else { throw .activationReviewRequired }

    return file
  }

  private func savedWorkflow(
    _ id: String, in file: ConfigurationFile, throughTrigger: Bool,
  ) throws(ServiceIPC.Failure) -> ConfigurationDocument.Workflow {
    do {
      return try file.workflowForRun(id, throughTrigger: throughTrigger)
    } catch {
      throw Self.failure(for: error)
    }
  }

  private func requireCurrentManualOptIn(_ plan: inout WorkflowPlan) throws(ServiceIPC.Failure) {
    guard plan.savedRun.optedInRevision == nil else { return }

    let manualRoot = plan.invocation.origin == .manual && plan.workflow.requiresTriggerForRun == true
    guard manualRoot || Self.usesNestedManualOptIn(plan.support, in: plan.file) else { return }
    guard let configurationURL else { throw .staleConfiguration }

    // Nested calls and replay use the same saved bytes as the original admission.
    let revision = SavedFileRevision(url: configurationURL, source: plan.configuration.source)
    try revision.validate()
    plan.savedRun.optedInRevision = revision
  }

  private static func usesNestedManualOptIn(
    _ support: ConfigurationDocument.Workflow.ExecutionSupport, in file: ConfigurationFile,
  ) -> Bool {
    guard case let .steps(steps) = support else { return false }

    return steps.contains { step in
      guard case let .runWorkflow(call, child) = step else { return false }

      return file.configurations.lazy.flatMap(\.groups).flatMap(\.workflows).contains {
        $0.id == call.workflowID && $0.requiresTriggerForRun == true
      } || usesNestedManualOptIn(.steps(child), in: file)
    }
  }

  private func originalBinding(
    _ workflow: ConfigurationDocument.Workflow, invocation: Invocation, file: ConfigurationFile,
  ) throws(ServiceIPC.Failure) -> Bool {
    let id = invocation.id
    let origin = invocation.origin
    let fromOriginalBinding: Bool
    if case .keyboardTrigger = origin, workflow.importedKeyboardRoute != nil {
      fromOriginalBinding = true
    } else if case .keyboardTrigger = origin, workflow.reviewedOriginalKeyCode != nil {
      guard file.keyboardActivations().contains(where: { $0.originalKey != nil && $0.workflowID == id }) else {
        throw .unsupportedWorkflow
      }

      fromOriginalBinding = true
    } else {
      fromOriginalBinding = false
    }
    return fromOriginalBinding
  }

  private func replay(_ plan: inout WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let origin = plan.invocation.origin
    switch origin {
    case .manual: break
    case .keyboardTrigger where plan.workflow.keyboardActivation != nil: break
    case .keyboardTrigger where plan.fromOriginalBinding: break
    default: throw .unsupportedWorkflow
    }
    guard let lastWorkflowID = repeatHistory.workflowID else {
      RunDiagnostics.active?.record("repeat empty")
      return .noOp
    }

    RunDiagnostics.active?.record("repeat target", workflow: lastWorkflowID)

    let workflow = try savedWorkflow(lastWorkflowID, in: plan.file, throughTrigger: origin != .manual)
    let support = plan.file.executionSupport(for: workflow)
    plan.workflow = workflow
    plan.support = support
    plan.isReplay = true
    try requireCurrentManualOptIn(&plan)
    if case let .keyboardTrigger(pid) = origin, case let .steps(steps) = support {
      let replay = Self.keyboardReplayStep(steps, workflow: workflow)
      if let replay { return try await replayKeyboard(plan, pid: pid, step: replay) }
      if workflow.requiresTriggerForRun == true {
        guard let app = frontmostApplication(), app.processIdentifier == pid, let bundle = app.bundleIdentifier,
              isApplicationRunning(app), !secureInput(),
              permitsKeyboardReplay(plan.invocation.id, in: plan.file, bundle: bundle),
              permitsKeyboardReplay(workflow.id, in: plan.file, bundle: bundle)
        else { throw .unsupportedWorkflow }

        plan.replayRecipient = app
      }
    }
    guard workflow.hasOnlyRepeatableCommands,
          origin == .manual || support.supportsKeyboardActivation else { throw .unsupportedWorkflow }

    return nil
  }

  private func replayKeyboard(
    _ plan: WorkflowPlan, pid: pid_t, step: WorkflowRuntime.Step<Action>,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let savedRun = plan.savedRun
    guard let app = matchedApplication ?? frontmostApplication(), app.processIdentifier == pid,
          let bundle = app.bundleIdentifier, !secureInput() else { return .noOp }

    // Repeat and its target have independent approvals and application scopes.
    guard permitsKeyboardReplay(id, in: file, bundle: bundle),
          let target = cachedOriginalRoute(workflow.id, in: file), target == workflow.importedKeyboardRoute,
          target.matchesScope(bundle) else { throw .unsupportedWorkflow }
    guard app.launchDate != nil || target.reviewedResize != nil else { return .noOp }

    var windowID: CGWindowID?
    if target.reviewedResize != nil {
      guard hasAccessibility() else { throw .accessibilityRequired }
      guard let window = try? await focusedWindow(app), window.id != 0, window.matches(app),
            repeatHistory.workflowID == workflow.id, !configurationReloadFailed, !secureInput(),
            originalRoutes?.layout.isCurrent == true, !Task.isCancelled else { return .noOp }

      windowID = window.id
    }
    return try await execute(
      [step], id: workflow.id, lane: .serial, origin: origin,
      savedRun: savedRun, matchedApplication: app,
      matchedWindowID: windowID, guardedPlayback: step.payload.postsInput,
    ).outcome
  }

  private func performWorkflow(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    if let result = try await copyHandoff(plan) { return result }
    if let result = try await launchMode(plan) { return result }
    if let result = try await desktopFallback(plan) { return result }
    if let result = try await showPanel(plan) { return result }
    if let result = try switchMode(plan) { return result }
    if let result = try await menuNotice(plan) { return result }
    if let result = try await reviewedUI(plan) { return result }
    let support = playbackSupport(plan)
    if let result = try await wrapperOpen(plan) { return result }
    guard case let .steps(supported) = support else { throw .unsupportedWorkflow }

    if let result = try disableMode(plan, supported: supported) { return result }
    return try await runSupported(plan, supported: supported)
  }
}
