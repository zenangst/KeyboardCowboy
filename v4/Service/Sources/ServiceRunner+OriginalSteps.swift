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
  func resolveSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let id = plan.invocation.id
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    if fromOriginalBinding, let applicationScript = workflow.importedKeyboardRoute?.applicationScript {
      guard !isReplay, !fromEditor, workflow.originalApplicationScript == applicationScript, supported.count == 2,
            case let .application(open) = supported[0], open == applicationScript.application,
            case let .appleScript(script) = supported[1], script == applicationScript.script
      else {
        throw .unsupportedWorkflow
      }

      return [
        .init(metadata: open.meta, payload: .reviewedScriptAppOpen(open)),
        .init(metadata: script.meta, payload: .appleScript(script)),
      ]
    } else if fromOriginalBinding, let key = workflow.importedKeyboardRoute?.keyTap {
      let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      guard let layout, workflow.originalKeyTap(layout: layout) == key,
            supported.count == 1,
            case let .keyboardSequence(sequence) = supported[0] else { throw .unsupportedWorkflow }

      // v3's single enabled keyboard-command path bypasses the command scheduler and its delay.
      var meta = sequence.meta
      meta.delay = nil
      return [.init(metadata: meta, payload: .originalKeyTap(key))]
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let review = route.relocatedOpen {
      guard !fromEditor, !isReplay, matchedApplication?.launchDate != nil,
            let bundle = matchedApplication?.bundleIdentifier,
            route.matchesScope(bundle), cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      return [.init(metadata: review.command.meta, payload: .relocatedOpen(review))]
    } else if fromOriginalBinding, let command = workflow.importedKeyboardRoute?.application {
      guard !isReplay, command == workflow.originalHideApplication else { throw .unsupportedWorkflow }

      if workflow.importedKeyboardRoute?.isStandaloneHide == true {
        guard matchedApplication?.launchDate != nil,
              matchedApplication?.bundleIdentifier == command.application.bundleIdentifier,
              !secureInput() else { return nil }
      }

      return [.init(metadata: command.meta, payload: .originalHide(command))]
    }
    return try navigationSteps(plan, supported: supported)
  }

  private func navigationSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let id = plan.invocation.id
    let keyboardShell = plan.invocation.keyboardShell
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    if fromOriginalBinding, let target = workflow.importedKeyboardRoute?.switchSpaceBundleIdentifier {
      guard let command = workflow.originalSwitchSpaceApplication,
            command.application.bundleIdentifier == target else { throw .unsupportedWorkflow }

      if workflow.importedKeyboardRoute?.claimsSharedPrefix == true {
        guard Self.hasSavedApplication(command) else {
          reportUnavailableApplication(command, plan: plan) { ApplicationOpenFailure.unavailable(command) }
          throw .unsupportedWorkflow
        }

        return [.init(metadata: command.meta, payload: .originalApplicationOpen(command, requiresRegisteredURL: true))]
      } else {
        return [.init(metadata: command.meta, payload: .savedApplicationOpen(command))]
      }
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let bridge = route.spaceBridge {
      guard !fromEditor, !isReplay, keyboardShell == nil, matchedApplication?.launchDate != nil,
            cachedOriginalRoute(id, in: file) == route,
            let row = workflow.commands.first else { throw .unsupportedWorkflow }

      return [.init(metadata: .init(id: row.id), payload: Self.navigationAction(bridge.action))]
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, route.focusBridge != nil {
      guard !fromEditor, !isReplay, keyboardShell == nil, matchedApplication?.launchDate != nil,
            cachedOriginalRoute(id, in: file) == route, let kind = route.windowFocusKind,
            let row = workflow.commands.first else { throw .unsupportedWorkflow }

      return [.init(metadata: .init(id: row.id), payload: .focus(kind))]
    }
    return try systemSteps(plan, supported: supported)
  }

  private func systemSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let id = plan.invocation.id
    let matchedApplication = plan.invocation.matchedApplication
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let route = fromOriginalBinding ? workflow.importedKeyboardRoute : nil
    let notice = route?.sharedDismissal ?? route?.sharedOpenNotification ?? route?.sharedOpenNotificationDetails
    if let route, let meta = notice {
      guard !isReplay, matchedApplication?.launchDate != nil, let bundle = matchedApplication?.bundleIdentifier,
            route.matchesScope(bundle),
            cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      let action: SystemCommand.Action = route
        .sharedDismissal != nil ? .dismissNotification :
        (route.sharedOpenNotification != nil ? .openNotification : .openNotificationDetails)
      return [.init(metadata: meta, payload: .notification(action))]
    }
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let action = route.systemAction {
      guard !route.peeksLastApplication, !isReplay, let original = workflow.originalSystemAction,
            action == original.kind,
            let effect = SystemCommand.Action(rawValue: action) else { throw .unsupportedWorkflow }

      if route.claimsSharedPrefix == true {
        // Window actions can pin the live application even when macOS omits its launch date.
        guard let matchedApplication,
              matchedApplication
                .launchDate != nil || effect == .fillAllOpenWindows || effect == .minimizeAllOpenWindows,
              RunState.Target(application: matchedApplication).matches(frontmostApplication())
        else { throw .unsupportedWorkflow }
      }

      return [.init(metadata: original.meta, payload: .originalSystem(effect))]
    }
    return try originalMenuSteps(plan, supported: supported)
  }

  private func originalMenuSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let id = plan.invocation.id
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let original = fromOriginalBinding && !isReplay && workflow.importedKeyboardRoute != nil
    if original, let focus = workflow.importedOriginalWindowFocus {
      guard let route = cachedOriginalRoute(id, in: file),
            let bundle = frontmostApplication()?.bundleIdentifier,
            route.allowedBundles.isEmpty || route.allowedBundles.contains(bundle),
            route.excludedBundleIdentifiers?.contains(bundle) != true,
            let selection = ServiceWindowCommands.SavedFocus(focus.kind) else { throw .unsupportedWorkflow }

      return [.init(metadata: focus.meta, payload: .originalWindowFocus(selection))]
    } else if fromOriginalBinding, !isReplay, let pair = workflow.importedKeyboardRoute?.applicationMenu {
      guard workflow.importedKeyboardRoute?.claimsSharedPrefix == true else { throw .unsupportedWorkflow }

      return [
        .init(metadata: pair.open.meta, payload: .launchForHandoff(pair.open)),
        .init(metadata: pair.menu.meta, payload: .originalMenuBar(pair.menu)),
      ]
    }
    return try pairSteps(plan, supported: supported)
  }

  private func pairSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let matchedApplication = plan.invocation.matchedApplication
    let workflow = plan.workflow
    let keyboardPair = plan.keyboardPair
    guard keyboardPair else { return try playbackSteps(plan, supported: supported) }

    if supported.count == 2, case let .menuBar(menu) = supported[0], case let .windowTiling(tile) = supported[1] {
      guard matchedApplication?.launchDate != nil else { throw .unsupportedWorkflow }

      return [.init(metadata: menu.meta, payload: .menuAndTileNewWindow(menu, tile.kind))]
    }
    let search = workflow.importedKeyboardRoute?.searchFieldText
    let selectionSearch = workflow.importedKeyboardRoute?.serialSelectionSearch == true
    guard matchedApplication?.launchDate != nil,
          (2 ... 3).contains(supported.count) || (supported.count == 4 && (search != nil || selectionSearch))
    else { throw .unsupportedWorkflow }

    return try supported.enumerated().map { index, step throws(ServiceIPC.Failure) in
      switch step {
      case let .application(command) where supported.count == 2 && index == 0: .init(
          metadata: command.meta,
          payload: .launchForHandoff(command),
        )
      case let .menuBar(menu)
        where supported.count == 2 || search != nil || selectionSearch || workflow.importedKeyboardRoute?
        .concurrentMenus == true: .init(
          metadata: menu.meta,
          payload: .originalMenuBar(menu),
        )
      case let .text(text) where supported.count == 2 && index == 0: .init(metadata: text.meta, payload: .text(text))
      case let .text(text) where index > 0 && search == text.input:
        .init(metadata: text.meta, payload: .searchFieldText(text.input))
      case let .keyboardSequence(keys): .init(metadata: keys.meta, payload: .keyboardSequence(keys))
      default: throw .unsupportedWorkflow
      }
    }
  }

  private func playbackSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let matchedApplication = plan.invocation.matchedApplication
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let guardedPlayback = plan.guardedPlayback
    let original = fromOriginalBinding && !isReplay && workflow.importedKeyboardRoute != nil
    if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute?.textDigest != nil {
      guard matchedApplication != nil, supported.count == 1,
            case let .text(text) = supported[0] else { throw .unsupportedWorkflow }

      return [.init(metadata: text.meta, payload: .text(text))]
    } else if original, let menu = workflow.originalMenuBar {
      return [.init(metadata: menu.meta, payload: .originalMenuBar(menu))]
    } else if original, let command = workflow.originalOpenDestination {
      return [.init(metadata: command.meta, payload: .originalOpen(command))]
    } else if fromOriginalBinding, !isReplay, let sequence = workflow.importedKeyboardRoute?.generatedKeyboardSequence {
      // Repeating playback belongs to the physical press and release, never a queued tap.
      guard !guardedPlayback ||
        (matchedApplication != nil && workflow.importedKeyboardRoute?.usesPlaybackEdges == false)
      else { throw .unsupportedWorkflow }

      let action = workflow.importedKeyboardRoute?
        .newWindowTiling
        .map { Action.openAndTileNewWindow(sequence, $0) } ?? .keyboardSequence(sequence)
      var metadata = sequence.meta
      // The original shortcut used a separate opt-in HUD, not a command notification.
      if Self.isNativeScopedKeyboardOnlyPlayback(workflow) { metadata.notification = nil }
      return [.init(metadata: metadata, payload: action)]
    }
    return try destinationSteps(plan, supported: supported)
  }

  private func destinationSteps(_ plan: WorkflowPlan, supported: Supported) throws(ServiceIPC.Failure) -> Steps? {
    let id = plan.invocation.id
    let origin = plan.invocation.origin
    let cliLocation = plan.invocation.cliLocation
    let configuration = plan.configuration
    let file = plan.file
    let workflow = plan.workflow
    let fromOriginalBinding = plan.fromOriginalBinding
    let isReplay = plan.isReplay
    let fromEditor = plan.fromEditor
    let original = fromOriginalBinding && !isReplay && workflow.importedKeyboardRoute != nil
    let fallback = isReplay || workflow.importedKeyboardRoute == nil || !workflow.hasNativeImportedKeyboardAction
    let route = workflow.importedKeyboardRoute
    let sequence = original && (route?.keys.count ?? 0) > 1 ? workflow.originalApplicationSequenceOpen : nil
    if let route, let command = sequence, route.claimsSharedPrefix == true || !command.modifiers.isEmpty {
      guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
            file.approvedImportedKeyboardRoutes(layout: layout)[id] == route,
            let bundle = frontmostApplication()?.bundleIdentifier, route.matchesScope(bundle)
      else {
        throw .unsupportedWorkflow
      }
      guard Self.hasSavedApplication(command, requiresRegisteredURL: false) else {
        reportUnavailableApplication(command, plan: plan) {
          ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: false)
        }
        throw .unsupportedWorkflow
      }

      return [.init(metadata: command.meta, payload: .originalApplicationOpen(command))]
    } else if fromOriginalBinding, fallback {
      guard supported.count == 1, let original = workflow.reviewedOriginalOpen else { throw .unsupportedWorkflow }

      return [.init(
        metadata: original.command.meta,
        payload: .originalApplication(original.url, bundleID: original.command.application.bundleIdentifier),
      )]
    } else {
      return try Self
        .makeSteps(supported, workflowID: workflow.id) { workflowID, commandID throws(ServiceIPC.Failure) in
          guard origin == .manual, !fromEditor, !isReplay, let cliLocation,
                cliLocation.isDefault, cliLocation.url.isFileURL else { throw .unsupportedWorkflow }

          return try ApprovedInlineShell(
            document: configuration, location: cliLocation, workflowID: workflowID, commandID: commandID,
          )
        }
    }
  }
}
