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
  func launchMode(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let keyboardShell = plan.invocation.keyboardShell
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    let workflowSession = plan.workflowSession
    guard let route = workflow.importedKeyboardRoute, route.modeLaunch != nil else { return nil }
    guard fromOriginalBinding, !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication,
          matchedApplication.launchDate != nil,
          let configurationID = file.configurations.first?.id, let modeID = route.requiredModeID,
          cachedOriginalRoute(id, in: file) == route,
          let layout = originalRoutes?.layout else { throw .unsupportedWorkflow }

    let mode = LegacyUserModeState.Key(configurationID: configurationID, modeID: modeID)
    let revision = configurationRevision
    guard let generation = legacyUserModes.generation(mode, enabled: true),
          try await runGate.acquire(.rejectIfBusy) else { return .noOp }

    defer { runGate.release() }
    let delivery = keystrokeDelivery()
    var expected = matchedApplication
    func current(_ enabled: Bool) -> UUID? {
      guard self.workflowSession == workflowSession, configurationRevision == revision, !configurationReloadFailed,
            !runGate.isStopped, layout.isCurrent, !secureInput(), hasAccessibility(), canPost(),
            isApplicationRunning(expected), frontmostApplication() == expected else { return nil }

      return legacyUserModes.generation(mode, enabled: enabled)
    }
    do {
      let outcome = try await GuardedApplicationLaunch.dispatch(
        (workflow, layout),
        press: .init(enabled: true, generation: generation, current: current, deadline: .now + .seconds(7)),
        inventory: .init(registrations: modeHost.registrations, running: modeHost.running),
        tap: { key in
          try self.modeHost.tap(key, matchedApplication, delivery)
          return true
        }, launchAndWait: { url, activates, deadline in
          guard let result = try await self.modeHost.open(url, activates, deadline) else { return nil }

          if activates {
            guard let front = self.frontmostApplication(), front.processIdentifier == result.pid,
                  front.launchDate == result.launched else { return nil }

            expected = front
          }
          return result
        },
      )
      return outcome == .completed ? .succeeded : .noOp
    } catch { return .noOp }
  }

  func desktopFallback(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let keyboardShell = plan.invocation.keyboardShell
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let savedRun = plan.savedRun
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    guard fromOriginalBinding, let route = workflow.importedKeyboardRoute else { return nil }

    let navigation = workflow.commands.contains { if case .navigation = $0.content { true } else { false } }
    guard route.desktopFallback != nil || navigation else { return nil }
    guard cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

    let override = originalRoutes?.routes.values.first { $0.modeLaunch?.ownerID == id }
    let fallback = route.desktopFallback
    let action = fallback?.action ?? override?.modeLaunch?.action
    let inactive = fallback?.inactiveModeID ?? override?.requiredModeID
    if let action, let inactive {
      guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication,
            matchedApplication.launchDate != nil,
            let configurationID = file.configurations.first?.id,
            let row = workflow.commands.first else { throw .unsupportedWorkflow }

      return try await execute(
        [.init(metadata: .init(id: row.id), payload: Self.navigationAction(action))],
        id: id, lane: .serial, origin: origin, savedRun: savedRun,
        matchedApplication: matchedApplication, requiredMode: .init(
          configurationID: configurationID,
          modeID: inactive,
        ),
        modeEnabled: false,
      ).outcome
    }
    return nil
  }

  func switchMode(_ plan: WorkflowPlan) throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let pair = route.modeSwitch {
      guard !fromEditor, !isReplay, let matchedApplication, let date = matchedApplication.launchDate,
            frontmostApplication()?.launchDate == date, let bundle = matchedApplication.bundleIdentifier,
            route.matchesScope(bundle), cachedOriginalRoute(id, in: file) == route,
            let configurationID = file.configurations.first?.id else { throw .unsupportedWorkflow }
      guard !Task.isCancelled else { return .noOp }

      runGate.interruptSearch()
      guard runGate.canAcquireImmediately else { return .noOp }

      // Publish the two ordered session edits together, never a half-switched state.
      var next = legacyUserModes
      let key = LegacyUserModeState.Key(configurationID: configurationID, modeID: pair.toggleID)
      do {
        _ = try next.apply(.toggle, to: key)
        _ = try next.apply(.disable, to: .init(configurationID: configurationID, modeID: pair.disableID))
      } catch { throw .unsupportedWorkflow }
      legacyUserModes = next
      let output = ServiceWorkflowValues.legacyUserModeOutput(
        .toggle,
        name: pair.notification.name,
        isEnabled: next.enabledModes.contains(key),
      )
      _ = presentNotification(pair.notification.id, .success(output))
      return .succeeded
    }
    return nil
  }

  func disableMode(
    _ plan: WorkflowPlan, supported: Supported,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let mode = route.disableModeID {
      guard !fromEditor, !isReplay, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            cachedOriginalRoute(id, in: file) == route, supported.count == 1,
            case let .legacyUserMode(.disable, configurationID, modeID, _) = supported[0],
            modeID == mode else { throw .unsupportedWorkflow }

      let key = LegacyUserModeState.Key(configurationID: configurationID, modeID: modeID)
      guard !Task.isCancelled, legacyUserModes.enabledModes.contains(key) else { return .noOp }

      runGate.interruptSearch()
      guard runGate.canAcquireImmediately else { return .noOp }

      do {
        return try legacyUserModes.apply(.disable, to: key) ? .succeeded : .noOp
      } catch { throw .unsupportedWorkflow }
    }
    return nil
  }
}
