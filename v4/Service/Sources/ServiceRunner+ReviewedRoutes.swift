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
  func copyHandoff(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let keyboardShell = plan.invocation.keyboardShell
    let configuration = plan.configuration
    let savedRun = plan.savedRun
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    if let (location, review) = keyboardShell, let handoff = review.copyHandoff {
      guard case let .keyboardTrigger(pid) = origin, !fromOriginalBinding, !fromEditor, !isReplay,
            review.authorizesKeyboardCommand(handoff.start.meta.id, workflow: id, in: configuration),
            let app = frontmostApplication(), app.processIdentifier == pid,
            let bundle = app.bundleIdentifier,
            review.binding?.matchesScope(bundle) == true else { throw .unsupportedWorkflow }

      let approval = ApprovedInlineShell(review: review, location: location, revision: configuration.source)
      return try await execute(
        [
          .init(metadata: handoff.start.meta, payload: .literalInlineShell(approval)),
          .init(metadata: handoff.copy.meta, payload: .keyboardSequence(handoff.copy)),
          .init(metadata: handoff.finish.meta, payload: .literalInlineShell(approval)),
        ],
        id: id, lane: .serial, origin: origin,
        savedRun: savedRun,
        inlineShellApprovals: [approval], matchedApplication: app,
      ).outcome
    }
    return nil
  }

  func showPanel(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let keyboardShell = plan.invocation.keyboardShell
    let matchedApplication = plan.invocation.matchedApplication
    let matchedWindowID = plan.invocation.matchedWindowID
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    let workflowSession = plan.workflowSession
    guard fromOriginalBinding, let route = workflow.importedKeyboardRoute,
          route.windowSwitcherDigest != nil || route.navigationMacro != nil else { return nil }
    guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication, matchedApplication.launchDate != nil,
          let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
          cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

    if let macroPanel {
      macroPanel.dismiss()
      return .noOp
    }
    guard !openingMacros else { return .noOp }

    if let windowSwitcher, windowSwitcher.isVisible {
      windowSwitcher.dismiss()
      return .noOp
    }
    if !Task.isCancelled { runGate.interruptSearch() }
    let revision = configurationRevision
    let current = { [weak self] in
      guard let self else { return false }

      return self.workflowSession == workflowSession && configurationRevision == revision &&
        runGate.canAcquireImmediately && !configurationReloadFailed && originalRoutes?.layout.isCurrent == true &&
        hasAccessibility() && canPost() && !secureInput()
    }
    guard !Task.isCancelled, current() else { return .noOp }

    if let macro = route.navigationMacro {
      return try await showMacro(macro.remove, matchedApplication, matchedWindowID, current)
    }
    windowSwitcher = presentSwitcher(matchedApplication, current)
    windowSwitcher?.onDismiss = { [weak self] in self?.windowSwitcher = nil }
    return .succeeded
  }

  private func showMacro(
    _ remove: Bool, _ matchedApplication: NSRunningApplication, _ matchedWindowID: CGWindowID?,
    _ current: @escaping () -> Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard let matchedWindowID, matchedWindowID != 0 else { throw .unsupportedWorkflow }

    openingMacros = true
    defer { openingMacros = false }
    let valid = { [weak self] in
      current() && self?.frontmostApplication() == matchedApplication && !matchedApplication.isTerminated
    }
    do {
      macroPanel = try await presentMacros(macros, remove, matchedApplication, matchedWindowID, valid)
    } catch { return .noOp }
    macroPanel?.onDismiss = { [weak self] in self?.macroPanel = nil }
    guard valid(), !Task.isCancelled else {
      macroPanel?.dismiss()
      return .noOp
    }

    return macroPanel == nil ? .noOp : .succeeded
  }

  func menuNotice(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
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
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let digest = route.menuNoticeDigest {
      guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle), cachedOriginalRoute(
              id,
              in: file,
            ) == route,
            let notice = workflow.originalNotifiedMenu, notice.digest == digest else { throw .unsupportedWorkflow }

      return try await execute(
        [.init(metadata: notice.menu.meta, payload: .originalMenuBar(notice.menu))],
        id: id, lane: .serial, origin: origin, savedRun: savedRun,
        matchedApplication: matchedApplication,
      ).outcome
    }
    return nil
  }

  func reviewedUI(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let matchedApplication = plan.invocation.matchedApplication
    let matchedWindowID = plan.invocation.matchedWindowID
    let file = plan.file
    let workflow = plan.workflow
    let savedRun = plan.savedRun
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    // These UI plans are keyboard-only and require an exact reviewed marker.
    guard fromOriginalBinding, let route = workflow.importedKeyboardRoute,
          route.sheetHandoff != nil || route.buttonPredicate != nil else { return nil }
    guard !fromEditor, !isReplay, let matchedApplication, matchedApplication.launchDate != nil,
          let matchedWindowID, matchedWindowID != 0, let bundle = matchedApplication.bundleIdentifier,
          route.matchesScope(bundle), cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

    if let predicate = route.buttonPredicate, let row = workflow.commands.first {
      return try await execute(
        [.init(metadata: .init(id: row.id), payload: .buttonPredicate(predicate))],
        id: id, lane: .concurrent, origin: origin, savedRun: savedRun,
        matchedApplication: matchedApplication, matchedWindowID: matchedWindowID,
      ).outcome
    }
    guard let sheet = route.sheetHandoff else { throw .unsupportedWorkflow }

    return try await execute(
      [
        .init(metadata: sheet.menu.meta, payload: .originalMenuBar(sheet.menu)),
        .init(metadata: sheet.button.meta, payload: .uiElement(sheet.button)),
      ],
      id: id, lane: workflow.execution == "concurrent" ? .concurrent : .serial, origin: origin,
      savedRun: savedRun,
      matchedApplication: matchedApplication, matchedWindowID: matchedWindowID,
    ).outcome
  }

  func wrapperOpen(_ plan: WorkflowPlan) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome? {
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
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let review = route.wrapperOpen {
      guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            route.claimsSharedPrefix == true,
            cachedOriginalRoute(id, in: file) == route,
            let row = workflow.commands.first(where: \.isEffectivelyEnabled) else { throw .unsupportedWorkflow }

      return try await execute(
        [.init(metadata: .init(id: row.id), payload: .wrapperOpen(review))],
        id: id,
        lane: .serial,
        origin: origin,
        savedRun: savedRun,
        matchedApplication: matchedApplication,
        guardedPlayback: true,
      ).outcome
    }
    return nil
  }

  func playbackSupport(_ plan: WorkflowPlan) -> ConfigurationDocument.Workflow.ExecutionSupport {
    let id = plan.invocation.id
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    guard fromOriginalBinding, !isReplay, !fromEditor, let route = workflow.importedKeyboardRoute,
          route.isStandalonePlayback, let sequence = route.generatedKeyboardSequence, sequence.meta.notification != nil,
          let row = workflow.commands.first, cachedOriginalRoute(id, in: file) == route
    else { return plan.support }

    if case .unsupported = row.content { return .steps([.keyboardSequence(sequence)]) }

    // A reviewed native shortcut can play without making its workflow manually runnable.
    guard Self.isNativeScopedKeyboardOnlyPlayback(workflow),
          plan.invocation.matchedApplication != nil else { return plan.support }

    return .steps([.keyboardSequence(sequence)])
  }

  static func isNativeScopedKeyboardOnlyPlayback(_ workflow: ConfigurationDocument.Workflow) -> Bool {
    guard workflow.importedKeyboardRoute?.isScopedNotifiedPlayback == true,
          workflow.preventsManualExecution == true,
          workflow.commands.count == 1, let row = workflow.commands.first, row.legacyPayload == nil
    else { return false }

    return row.editableKeyboardSequence != nil
  }
}
