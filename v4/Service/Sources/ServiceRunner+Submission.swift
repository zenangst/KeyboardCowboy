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
  typealias Supported = [ConfigurationDocument.Workflow.ExecutionStep]
  typealias Steps = [WorkflowRuntime.Step<Action>]
  func runSupported(
    _ plan: WorkflowPlan, supported: Supported,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let windowSteps = try reviewedWindowSteps(plan, supported: supported)
    let id = plan.invocation.id
    let keyboardShell = plan.invocation.keyboardShell
    let matchedApplication = plan.invocation.matchedApplication
    let inactiveGeneration = plan.invocation.inactiveGeneration
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    let keyboardPair = plan.keyboardPair
    var requiredMode: LegacyUserModeState.Key?
    if let inactiveGeneration {
      guard fromOriginalBinding, !fromEditor, !isReplay, keyboardShell == nil, matchedApplication?.launchDate != nil,
            let config = file.configurations.first, cachedOriginalRoutes(in: file) != nil,
            let fallback = originalRoutes?.inactive[id],
            fallback.route == workflow.importedKeyboardRoute,
            fallback.route.replacement == nil else { throw .unsupportedWorkflow }

      let key = LegacyUserModeState.Key(configurationID: config.id, modeID: fallback.mode)
      guard legacyUserModes.generation(key, enabled: false) == inactiveGeneration else { return .noOp }

      requiredMode = key
    }
    if keyboardPair, let mode = workflow.importedKeyboardRoute?.requiredModeID {
      guard let configurationID = file.configurations.first?.id else { throw .unsupportedWorkflow }

      requiredMode = .init(configurationID: configurationID, modeID: mode)
    }
    try authorizeOriginal(plan)
    // A reviewed relocation checks its replacement at dispatch, not the missing original.
    guard (fromOriginalBinding && workflow.importedKeyboardRoute?.relocatedOpen != nil) ||
      workflow.commands.allSatisfy({ allowsApplicationDestination($0, schemaVersion: file.schemaVersion) })
    else { throw .unsupportedWorkflow }

    let steps: Steps
    if let companion = plan.companion {
      steps = [.init(metadata: companion.meta, payload: .originalApplicationOpen(companion))]
    } else if let (location, review) = plan.invocation.keyboardShell {
      return try await runShell(plan, supported: supported, location: location, review: review)
    } else if let windowSteps {
      steps = windowSteps
    } else {
      guard let resolved = try resolveSteps(plan, supported: supported) else { return .noOp }

      steps = resolved
    }
    return try await submit(
      plan, supported: supported, steps: steps, windowSteps: windowSteps, requiredMode: requiredMode,
    )
  }

  private func allowsApplicationDestination(
    _ row: ConfigurationDocument.CommandRow, schemaVersion: Int,
  ) -> Bool {
    let isCurrentSchema = schemaVersion == ConfigurationFile.currentVersion
    if isCurrentSchema, case let .application(app) = row.content, app.action == .open, app.application.path.isEmpty {
      // A schema-1 ID-only Open is checked and pinned when its execution step is built.
      return true
    }
    return row.importedApplicationIsAvailable(registrations: modeHost.registrations)
  }

  private func reviewedWindowSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let matchedApplication = plan.invocation.matchedApplication
    let matchedWindowID = plan.invocation.matchedWindowID
    let file = plan.file
    let workflow = plan.workflow
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    guard case .keyboardTrigger = origin,
          let route = workflow.importedKeyboardRoute,
          route.reviewedButton != nil || route.reviewedResize != nil || route.reviewedTidy != nil
    else { return nil }
    guard let matchedApplication, let matchedWindowID, matchedWindowID != 0,
          !fromEditor, !isReplay,
          supported.count == (route.followUpButton == nil ? 1 : 2) + (route.remainingResizes?.count ?? 0),
          cachedOriginalRoute(id, in: file) == route,
          let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
          let current = frontmostApplication(), current == matchedApplication,
          WindowFocusTarget(
            id: matchedWindowID,
            pid: matchedApplication.processIdentifier,
            launchDate: matchedApplication.launchDate,
            undatedApplication: route.reviewedResize != nil || route.reviewedTidy != nil ? matchedApplication : nil,
          ).matches(current),
          isApplicationRunning(matchedApplication)
    else { throw .unsupportedWorkflow }

    switch supported[0] {
    case var .uiElement(button):
      button.searchScope = route.reviewedButton?.searchScope
      button.preferredSidebarRow = route.reviewedButton?.preferredSidebarRow
      guard button.isValid, button == route.reviewedButton else { throw .unsupportedWorkflow }

      var presses = [WorkflowRuntime.Step<Action>(metadata: button.meta, payload: .uiElement(button))]
      if let next = route.followUpButton {
        guard case let .uiElement(second) = supported[1], second == next else { throw .unsupportedWorkflow }

        presses.append(.init(metadata: second.meta, payload: .uiElement(second)))
      }
      return presses
    case let .windowTidy(tidy) where tidy == route.reviewedTidy:
      return [.init(metadata: tidy.meta, payload: .tidy(tidy))]
    case .windowManagement:
      guard let resize = Self.resizeStep(supported, route: route) else { throw .unsupportedWorkflow }

      return [resize]
    default: throw .unsupportedWorkflow
    }
  }

  private func authorizeOriginal(_ plan: WorkflowPlan) throws(ServiceIPC.Failure) {
    let id = plan.invocation.id
    let matchedApplication = plan.invocation.matchedApplication
    let inactiveGeneration = plan.invocation.inactiveGeneration
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let keyboardPair = plan.keyboardPair
    guard fromOriginalBinding, let route = workflow.importedKeyboardRoute else { return }

    let playback = keyboardPair || route.keyTap != nil || route.generatedKeyboardSequence != nil
    let app = route.application != nil || route.switchSpaceBundleIdentifier != nil || route.applicationMenu != nil
    let command = route.systemAction != nil || route.textDigest != nil || workflow.originalOpenDestination != nil
    guard playback || app || command || workflow.originalMenuBar != nil else { return }

    let routeMatches = if inactiveGeneration != nil {
      originalRoutes?.inactive[id]?.route == route
    } else if playback || route.textDigest != nil || route.systemAction != nil {
      cachedOriginalRoute(id, in: file) == route
    } else {
      (try? KeyCodeSystem.Layout.LegacyShortcutLookup.current())
        .map { file.approvedImportedKeyboardRoutes(layout: $0)[id] == route } ?? false
    }
    let currentBundle = (matchedApplication ?? frontmostApplication())?.bundleIdentifier
    let bundleMatches = currentBundle
      .map { route.allowedBundles.isEmpty || route.allowedBundles.contains($0) } ?? false
    let bundleExcluded = currentBundle.map { route.excludedBundleIdentifiers?.contains($0) == true } ?? true
    guard routeMatches, bundleMatches, !bundleExcluded else {
      throw .unsupportedWorkflow
    }
  }

  private func runShell(
    _ plan: WorkflowPlan, supported: Supported, location: ConfigurationLocation, review: InlineShellApproval.Review,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let steps: Steps
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let configuration = plan.configuration
    let workflow = plan.workflow
    let savedRun = plan.savedRun
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    guard case let .keyboardTrigger(pid) = origin, !fromEditor, !isReplay,
          let row = workflow.commands.first(where: { $0.id == review.commandID })?.id,
          review.authorizesKeyboardCommand(row, workflow: id, in: configuration),
          let app = frontmostApplication(), app.processIdentifier == pid,
          let bundle = app.bundleIdentifier,
          review.binding?.matchesScope(bundle) == true else { throw .unsupportedWorkflow }

    let approval = ApprovedInlineShell(review: review, location: location, revision: configuration.source)
    if let binding = review.binding, binding.applicationScript != nil {
      return try await runReviewedApplicationScript(
        plan, supported: supported, review: review, app: app, location: location,
      )
    }
    guard supported.count == 1,
          !fromOriginalBinding ||
          Self.matchesImportedExecutable(workflow, step: supported[0], review: review, schema: plan.file.schemaVersion)
    else { throw .unsupportedWorkflow }

    switch supported[0] {
    case let .shortcut(command)
      where review.shortcutID != nil && review.shortcutID == UUID(uuidString: command.shortcutIdentifier):
      guard app.launchDate != nil, review.shortcutLayout?.isCurrent == true,
            InlineShellApproval.isApproved(review, at: location) else { throw .staleConfiguration }

      return try await execute(
        [.init(metadata: command.meta, payload: .keyboardShortcut(approval))], id: id, lane: .concurrent,
        origin: origin,
        savedRun: savedRun, matchedApplication: app,
      ).outcome
    case let .literalInlineShell(command, owner, commandID)
      where owner == id && commandID == row && !review.isKeyboardAppleScript:
      steps = [.init(metadata: command.meta, payload: .literalInlineShell(approval))]
    case let .appleScript(command) where review.isKeyboardAppleScript && command.id == row:
      if review.compiledAppleScript != nil {
        guard app.launchDate != nil, case .path = command.source else { throw .unsupportedWorkflow }
      }
      steps = [.init(metadata: command.meta, payload: .appleScript(command, approval: approval))]
    default: throw .unsupportedWorkflow
    }
    return try await submit(plan, supported: supported, steps: steps, windowSteps: nil, requiredMode: nil)
  }

  static func matchesImportedExecutable(
    _ workflow: ConfigurationDocument.Workflow, step: ConfigurationDocument.Workflow.ExecutionStep,
    review: InlineShellApproval.Review, schema: Int,
  ) -> Bool {
    guard schema == ConfigurationFile.currentVersion || schema == ConfigurationFile.nativeVersion,
          workflow.commands.count == 1, let marker = workflow.importedKeyboardRoute,
          marker.keys.count == 1, let binding = review.binding,
          case let .literalInlineShell(command, _, _) = step, command.shellExecution == .executable,
          case let .path(path) = command.source, review.executableShellArguments == [path] else { return false }

    return marker.matchesPlainClaim(of: binding)
  }

  private func runReviewedApplicationScript(
    _ plan: WorkflowPlan, supported: Supported, review: InlineShellApproval.Review, app: NSRunningApplication,
    location: ConfigurationLocation,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard let applicationScript = review.binding?.applicationScript else { throw .unsupportedWorkflow }

    let approval = ApprovedInlineShell(review: review, location: location, revision: plan.configuration.source)
    let row = review.commandID
    guard supported.count == 2, plan.workflow.importedKeyboardRoute == review.binding,
          plan.workflow.originalApplicationScript == applicationScript,
          applicationScript.script.meta.id == row, app.launchDate != nil,
          let resolved = try resolveSteps(plan, supported: supported), resolved.count == 2,
          case let .appleScript(script, _) = resolved[1].payload, script.id == row,
          case let .reviewedScriptAppOpen(command) = resolved[0].payload,
          command == applicationScript.application else { throw .unsupportedWorkflow }

    var steps = resolved
    steps[1] = .init(metadata: resolved[1].metadata, payload: .appleScript(script, approval: approval))
    return try await submit(plan, supported: supported, steps: steps, windowSteps: nil, requiredMode: nil)
  }

  private func submit(
    _ plan: WorkflowPlan, supported: Supported, steps: Steps, windowSteps: Steps?,
    requiredMode: LegacyUserModeState.Key?,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    var savedRun = plan.savedRun
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let keyboardShell = plan.invocation.keyboardShell
    let matchedApplication = plan.replayRecipient ?? plan.invocation.matchedApplication
    let matchedWindowID = plan.invocation.matchedWindowID
    let inactiveGeneration = plan.invocation.inactiveGeneration
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let keyboardPair = plan.keyboardPair
    let guardedPlayback = plan.guardedPlayback
    let importedKeys = fromOriginalBinding && workflow.importedKeyboardRoute?.generatedKeyboardSequence != nil
    let playback = heldWorkflowIDs.contains(id) || importedKeys
    let single = !isReplay && playback && steps.count == 1
    let approvedPlayback = if case .keyboardTrigger = origin, single, case .keyboardSequence = steps[0].payload {
      true
    } else { false }
    guard origin == .manual || windowSteps != nil || approvedPlayback || keyboardPair || keyboardShell != nil ||
      !steps.contains(where: \.payload.requiresManualOrigin)
    else {
      throw .unsupportedWorkflow
    }

    let approvals = steps.flatMap(\.payload.inlineShellApprovals)
    savedRun.shouldRecord = switch origin {
    case .manual, .keyboardTrigger:
      inactiveGeneration == nil && !keyboardPair && !isReplay && approvals.isEmpty &&
        ((windowSteps == nil && !guardedPlayback && workflow.hasOnlyRepeatableCommands) ||
          (fromOriginalBinding && Self.keyboardReplayStep(supported, workflow: workflow) != nil))
    case .applicationTrigger: false
    }
    return try await execute(
      pinPathlessOpens(steps, schemaVersion: plan.file.schemaVersion),
      id: workflow.id, lane: workflow.execution == "concurrent" ? .concurrent : .serial, origin: origin,
      savedRun: savedRun,
      inlineShellApprovals: approvals,
      matchedApplication: matchedApplication, matchedWindowID: windowSteps == nil ? nil : matchedWindowID,
      guardedPlayback: keyboardPair || guardedPlayback, requiredMode: requiredMode,
      modeEnabled: inactiveGeneration == nil,
    ).outcome
  }

  private func pinPathlessOpens(_ steps: Steps, schemaVersion: Int) throws(ServiceIPC.Failure) -> Steps {
    try steps.map { step throws(ServiceIPC.Failure) in
      switch step.payload {
      case let .savedApplicationOpen(command, _) where command.application.path.isEmpty:
        guard schemaVersion == ConfigurationFile.currentVersion,
              let pin = modeHost.savedOpenInventory.pinPathlessOpen(command) else { throw .unsupportedWorkflow }

        return .init(metadata: step.metadata, payload: .savedApplicationOpen(command, pin: pin))
      case let .runWorkflow(id, child):
        return try .init(
          metadata: step.metadata,
          payload: .runWorkflow(id, steps: pinPathlessOpens(child, schemaVersion: schemaVersion)),
        )
      default: return step
      }
    }
  }
}
