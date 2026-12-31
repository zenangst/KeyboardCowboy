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
  private func validate(_ run: SavedRun) throws(ServiceIPC.Failure) {
    guard !runGate.isStopped else { throw .unavailable }
    guard run.session == workflowSession else { throw .workflowsPaused }
    guard run.revision == configurationRevision, !configurationReloadFailed else { throw .staleConfiguration }
  }

  private struct ExecutionPlan {
    let steps: [WorkflowRuntime.Step<Action>]
    let id: String
    let origin: WorkflowRuntime.Origin
    let lane: WorkflowRuntime.Lane
    let direct: Bool
    let savedRun: SavedRun?
    let inlineShellApprovals: [ApprovedInlineShell]
    let matchedApplication: NSRunningApplication?
    let matchedWindowID: CGWindowID?
    let guardedPlayback: Bool
    let requiredMode: LegacyUserModeState.Key?
    let modeEnabled: Bool
    let activation: UUID?
    var interruptsSearch: Bool {
      guard case .keyboardTrigger = origin, matchedWindowID != nil, steps.count == 1,
            case let .uiElement(command) = steps[0].payload else { return false }

      return command.role == .staticText
    }
  }

  func execute(
    _ steps: [WorkflowRuntime.Step<Action>],
    id: String,
    lane: WorkflowRuntime.Lane,
    origin: WorkflowRuntime.Origin = .manual,
    direct: Bool = false,
    savedRun: SavedRun? = nil,
    inlineShellApprovals: [ApprovedInlineShell] = [],
    matchedApplication: NSRunningApplication? = nil,
    matchedWindowID: CGWindowID? = nil,
    guardedPlayback: Bool = false,
    requiredMode: LegacyUserModeState.Key? = nil,
    modeEnabled: Bool = true,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    let postsInput = steps.postsInput
    let submittedTarget = if direct, postsInput, let app = frontmostApplication(), !app.isTerminated {
      RunState.Target(application: app)
    } else {
      nil as RunState.Target?
    }
    let policy: ServiceRunGate.Policy = if !direct {
      .rejectIfBusy
    } else if steps.first?.payload.isNavigation == true {
      .latestNavigation
    } else {
      .enqueue
    }
    let activation = requiredMode.flatMap { legacyUserModes.generation($0, enabled: modeEnabled) }
    let submittedRevision = configurationRevision
    guard try await runGate.acquire(policy) else { return .init(.noOp) }

    var search: ServiceRunGate.Search?
    defer { runGate.release(search) }
    // A waiter may have received the slot just before a reload drained the queue.
    guard submittedRevision == configurationRevision else { throw .staleConfiguration }

    let plan = ExecutionPlan(
      steps: steps, id: id, origin: origin, lane: lane, direct: direct, savedRun: savedRun,
      inlineShellApprovals: inlineShellApprovals, matchedApplication: matchedApplication,
      matchedWindowID: matchedWindowID, guardedPlayback: guardedPlayback, requiredMode: requiredMode,
      modeEnabled: modeEnabled, activation: activation,
    )
    guard try admitted(plan) else { return .init(.noOp) }

    try checkPermissions(plan)
    let originalFrontmostApplication = frontmostApplication()
    var state = RunState(
      originalFrontmostApplication: originalFrontmostApplication,
      keystrokeDelivery: keystrokeDelivery(),
    )
    switch origin {
    case .applicationTrigger: break
    case .manual, .keyboardTrigger: state.standaloneApplicationOpen = steps.isStandaloneApplicationOpen
    }
    // v3's concurrent lane awaits each menu but a missing item does not stop the next lookup.
    state.concurrentHandoff = lane == .concurrent && guardedPlayback
    state.activationIsCurrent = savedRun?.activationIsCurrent
    if let savedRun, !attachGuards(plan, savedRun: savedRun, state: &state) { return .init(.noOp) }
    guard try pinTarget(plan, postsInput: postsInput, submittedTarget: submittedTarget, state: &state)
    else { return .init(.noOp) }

    return try await schedule(plan, state: state, search: &search)
  }

  private func admitted(_ plan: ExecutionPlan) throws(ServiceIPC.Failure) -> Bool {
    let modeEnabled = plan.modeEnabled
    let activation = plan.activation
    if let savedRun = plan.savedRun { try validate(savedRun) }
    if let requiredMode = plan.requiredMode,
       activation == nil || legacyUserModes
         .generation(requiredMode, enabled: modeEnabled) != activation { return false }
    if !modeEnabled, secureInput() || !hasAccessibility() || !canPost() || originalRoutes?.layout.isCurrent != true ||
      plan.matchedApplication != frontmostApplication() { return false }
    guard !runGate.isStopped else { throw .unavailable }
    guard !Task.isCancelled else { throw plan.origin == .manual ? .runCancelled : .unavailable }
    guard !plan.steps.isEmpty else { return false }

    return true
  }

  private func checkPermissions(_ plan: ExecutionPlan) throws(ServiceIPC.Failure) {
    for approval in plan.inlineShellApprovals { _ = try approval.approvedSource() }
    if plan.steps.contains(where: \.payload.usesAppleScript), !appleScriptAllowed() {
      throw .appleScriptHostApprovalRequired
    }

    if plan.steps.contains(where: \.payload.needsAccessibility) {
      guard hasAccessibility() else { throw .accessibilityRequired }
    }
    if plan.steps.contains(where: \.payload.switchesSpace) {
      guard canPost() else { throw .accessibilityRequired }
    }
  }

  private func attachGuards(_ plan: ExecutionPlan, savedRun: SavedRun, state: inout RunState) -> Bool {
    state.savedFile = configuration?.file
    state.validateRun = { [weak self] in
      guard let self else { throw RunFailure.serviceStopped }

      try validate(savedRun)
    }
    var pinnedWebApp: GuardedApplicationLaunch.Process?
    guard pinWebApp(plan, original: state.originalFrontmostApplication, pinned: &pinnedWebApp) else { return false }

    let steps = plan.steps
    let launchesForHandoff = if case .launchForHandoff = steps.first?.payload { true } else { false }
    let reviewedShortcut = if case .keyboardShortcut = steps.first?.payload { true } else { false }
    let review = plan.inlineShellApprovals.first?.review
    let guarded = plan.requiredMode != nil || pinnedWebApp != nil || reviewedShortcut || launchesForHandoff
    let pinned = plan.matchedWindowID != nil || plan.guardedPlayback || review?.copyHandoff != nil
    if guarded || pinned || review?.requiresPinnedKeyboardTarget == true {
      state.handoffIsCurrent = handoffCheck(plan, savedRun: savedRun, webApp: pinnedWebApp)
    }
    state.applyLegacyUserMode = { [weak self, revision = savedRun.revision, session = savedRun.session] action, key in
      try Task.checkCancellation()
      guard let self, !runGate.isStopped else { throw RunFailure.serviceStopped }
      guard workflowSession == session else { throw ServiceIPC.Failure.workflowsPaused }
      guard configurationRevision == revision, !configurationReloadFailed else { throw RunFailure.staleConfiguration }

      let changed = try legacyUserModes.apply(action, to: key)
      return (changed, legacyUserModes.enabledModes.contains(key))
    }
    return true
  }

  private func pinWebApp(
    _ plan: ExecutionPlan, original: NSRunningApplication?, pinned: inout GuardedApplicationLaunch.Process?,
  ) -> Bool {
    guard case .keyboardTrigger = plan.origin, case .originalMenuBar = plan.steps.first?.payload,
          let app = plan.matchedApplication ?? original, let bundle = app.bundleIdentifier,
          GuardedApplicationLaunch.requiresWebAppIdentity(bundle) else { return true }
    guard let file = configuration?.file, let route = cachedOriginalRoute(plan.id, in: file) else { return false }

    if !route.allowedBundles.isEmpty {
      guard let process = ModeLaunchHost.process(app),
            process.matchesWebAppScope(route, registrations: modeHost.registrations, running: modeHost.running)
      else { return false }

      pinned = process
    }
    return true
  }

  private func handoffCheck(
    _ plan: ExecutionPlan, savedRun: SavedRun, webApp: GuardedApplicationLaunch.Process?,
  ) -> @MainActor @Sendable () -> Bool {
    let id = plan.id
    let requiredMode = plan.requiredMode
    let modeEnabled = plan.modeEnabled
    let activation = plan.activation
    let guardedPlayback = plan.guardedPlayback
    let revision = savedRun.revision
    let session = savedRun.session
    return { [weak self] in
      guard let self else { return false }

      if let webApp {
        guard let route = originalRoutes?.routes[id], let front = frontmostApplication(),
              ModeLaunchHost.process(front) == webApp,
              webApp.matchesWebAppScope(route, registrations: modeHost.registrations, running: modeHost.running)
        else { return false }
      }
      return workflowSession == session && configurationRevision == revision && !configurationReloadFailed &&
        !runGate.isStopped &&
        (requiredMode.map { legacyUserModes.generation($0, enabled: modeEnabled) == activation } ?? true) &&
        (!guardedPlayback || originalRoutes?.layout.isCurrent == true)
    }
  }

  private func pinTarget(
    _ plan: ExecutionPlan, postsInput: Bool, submittedTarget: RunState.Target?, state: inout RunState,
  ) throws(ServiceIPC.Failure) -> Bool {
    let originalFrontmostApplication = state.originalFrontmostApplication
    if case let .keyboardTrigger(pid) = plan.origin {
      let app = plan.matchedApplication ?? originalFrontmostApplication
      guard let current = originalFrontmostApplication, current == app, let app,
            app.processIdentifier == pid, isApplicationRunning(app)
      else {
        log.debug("Not run: matched application changed or exited before scheduling")
        RunDiagnostics.active?.record("blocked targetChangedBeforeScheduling")
        return false
      }

      state.keyboardTarget = .init(application: app)
    }
    state.matchedWindowID = plan.matchedWindowID
    if postsInput {
      guard canPost() else { throw .accessibilityRequired }
      guard let app = originalFrontmostApplication,
            !app.isTerminated, app.processIdentifier != getpid(),
            !plan.direct || submittedTarget?.matches(app) == true else { return false }

      state.keyboardTarget = .init(application: app)
    }
    return true
  }

  private func schedule(
    _ plan: ExecutionPlan, state: RunState, search: inout ServiceRunGate.Search?,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    var state = state
    let origin = plan.origin
    let direct = plan.direct
    let forwarded: [ServiceIPC.Failure] = [.workflowsPaused, .appleScriptHostApprovalRequired]
    let request = WorkflowRuntime.Request(
      workflowID: plan.id, origin: origin, steps: plan.steps,
    )
    do {
      guard try await capture(plan, state: &state) else { return .init(.noOp) }

      return try await start(plan, request: request, state: &state, search: &search)
    } catch is CancellationError where origin == .manual {
      throw .runCancelled
    } catch let failure as ServiceIPC.Failure where forwarded.contains(failure) {
      throw failure
    } catch RunFailure.staleConfiguration, ServiceIPC.Failure.staleConfiguration {
      throw .staleConfiguration
    } catch RunFailure.serviceStopped, ServiceIPC.Failure.unavailable {
      throw .unavailable
    } catch RunFailure.keyboardTargetChanged {
      log.debug("Not run: keyboard target or input conditions changed before dispatch")
      RunDiagnostics.active?.record("blocked targetOrInputChanged")
      throw direct ? .commandFailed : .workflowFailed
    } catch let InlineShellLaunchFailure.authorization(failure) {
      throw failure
    } catch AppleScript.XPC.Failure.unconfirmed {
      throw .workflowOutcomeUnknown
    } catch InlineShellLaunchFailure.dispatch {
      throw .workflowFailed
    } catch {
      logFailure(error, plan: plan, originalFrontmostApplication: state.originalFrontmostApplication)
      throw direct ? .commandFailed : .workflowFailed
    }
  }

  private func start(
    _ plan: ExecutionPlan, request: WorkflowRuntime.Request<Action>, state: inout RunState,
    search: inout ServiceRunGate.Search?,
  ) async throws -> ServiceIPC.CommandResult {
    // Context capture can suspend across a reload; commit history only at scheduling.
    if let savedRun = plan.savedRun {
      guard state.keyboardTarget?.matches(frontmostApplication()) ?? true else { return .init(.noOp) }

      repeatHistory.scheduled(plan.id, eligible: savedRun.shouldRecord)
    }
    if plan.interruptsSearch {
      search = ServiceRunGate.Search()
      state.textSearch = search
    }
    let run = scheduler.start(request, from: .init(snapshot: state), lane: plan.lane)
    if let search { runGate.allowInterruption(of: search) { run.cancel() } }
    let result = try await withTaskCancellationHandler {
      try await run.value
    } onCancel: {
      run.cancel()
    }
    let snapshot = result.context.snapshot
    return .init(
      snapshot.changed || snapshot.invokedSystemAction ? .succeeded : .noOp,
      output: snapshot.commandOutput,
    )
  }

  private func capture(_ plan: ExecutionPlan, state: inout RunState) async throws -> Bool {
    do {
      return try await captureContextVariables(plan, state: &state)
    } catch {
      RunDiagnostics.active?.record("preflight failed reason=\(Self.failureReason(error))")
      throw error
    }
  }

  private func captureContextVariables(_ plan: ExecutionPlan, state: inout RunState) async throws -> Bool {
    let steps = plan.steps
    let origin = plan.origin
    let references = Set(steps.flatMap(\.payload.contextReferences))
    if !references.isEmpty {
      let app = frontmostApplication()
      guard state.keyboardTarget?.matches(app) ?? true,
            app != nil || !references.contains(where: \.usesAccessibility) else { return false }

      let source = references.contains(where: \.usesAccessibility) ? app.map(RunState.Target.init(application:)) : nil
      state.contextVariables = try await captureContext(references, app)
      if let source, !source.matches(frontmostApplication()) { return false }
      state.shellContextTarget = source
      for step in steps {
        guard case .literalInlineShell = step.payload else { continue }
        guard step.payload.contextReferences.allSatisfy({ state.contextVariables[$0.rawValue]?.isEmpty == false })
        else { return false }
      }
    }
    try state.validateRun()
    if origin == .manual { try Task.checkCancellation() }
    if case .keyboardTrigger = origin, Task.isCancelled {
      RunDiagnostics.active?.record("blocked cancelledBeforeScheduling")
      return false
    }
    if !references.isEmpty {
      for approval in plan.inlineShellApprovals { _ = try approval.authorizedSource() }
    }
    return true
  }

  private func logFailure(_ error: Error, plan: ExecutionPlan, originalFrontmostApplication: NSRunningApplication?) {
    if case HostInput.StaticTextFailure.submittedUnconfirmed = error {
      log.error("Sidebar selection submitted but not confirmed; stopped without retry")
    } else if let failure = error as? HostInput.GuardedTextFailure {
      log.debug("Insertion blocked: \(failure.rawValue, privacy: .public)")
    } else if let failure = error as? MenuBar.ManualSelectionError {
      switch failure {
      case .frontmostTargetChanged, .focusedWindowChanged: log.debug("Menu target changed")
      default: log.debug("Menu selection blocked: \(String(describing: failure), privacy: .public)")
      }
    } else if let failure = error as? AccessibilitySystem.Failure {
      log
        .error(
          """
          Accessibility \(String(describing: failure.kind), privacy: .public) in \
          \(failure.operation, privacy: .public); status \(failure.rawAXStatus ?? 0, privacy: .public)
          """,
        )
    } else if let failure = error as? Spaces.Navigator.Failure {
      if plan.steps.contains(where: { if case .moveWindowToDesktop = $0.payload { true } else { false } }) {
        let bundle = originalFrontmostApplication?.bundleIdentifier ?? "unknown"
        log
          .error(
            "Space command failed: \(String(describing: failure), privacy: .public) app=\(bundle, privacy: .public)",
          )
      } else {
        log.error("Space command failed: \(String(describing: failure), privacy: .public)")
      }
    } else {
      log
        .error(
          """
          Execution failed (\(String(reflecting: type(of: error)), privacy: .public)): \
          \(String(describing: error), privacy: .private)
          """,
        )
    }
  }
}
