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
  static func failure(for blocker: ConfigurationFile.RunBlocker) -> ServiceIPC.Failure {
    switch blocker {
    case .pendingReview: .activationReviewRequired
    case .notFound: .workflowNotFound
    case .ambiguousID: .ambiguousWorkflowID
    case .disabled: .workflowDisabled
    case .unsupported: .unsupportedWorkflow
    case .requiresExternalContext: .editorWorkflowRequiresExternalContext
    }
  }

  static func resizeStep(
    _ steps: [ConfigurationDocument.Workflow.ExecutionStep], route: ConfigurationFile.ImportedKeyboardRoute,
  ) -> WorkflowRuntime.Step<Action>? {
    guard let resize = route.reviewedResize else { return nil }

    let commands = [resize] + (route.remainingResizes ?? [])
    guard steps.count == commands.count else { return nil }

    for (step, command) in zip(steps, commands) {
      guard case let .windowManagement(current) = step, current == command else { return nil }
    }
    let action: Action = commands.count == 1 ? .management(resize.kind) : .resizeChain(commands.map(\.kind))
    return .init(metadata: resize.meta, payload: action)
  }

  static func keyboardReplayStep(
    _ steps: [ConfigurationDocument.Workflow.ExecutionStep], workflow: ConfigurationDocument.Workflow,
  ) -> WorkflowRuntime.Step<Action>? {
    guard let route = workflow.importedKeyboardRoute, route.requiredModeID == nil,
          route.focusBridge == nil else { return nil }

    if route.reviewedResize != nil { return resizeStep(steps, route: route) }
    guard workflow.commands.count == 1, steps.count == 1 else { return nil }

    switch steps[0] {
    case .navigation where workflow.hasNativeImportedKeyboardAction,
         .windowFocus where workflow.hasNativeImportedKeyboardAction:
      return nativeReplay(steps[0], workflow: workflow)
    case let .keyboardSequence(sequence):
      // The keyboard-only plan supplies a step for this press, not for Repeat Last.
      guard !isNativeScopedKeyboardOnlyPlayback(workflow),
            route.isStandalonePlayback, !route.usesPlaybackEdges, route.playbackHoldDuration == nil,
            route.newWindowTiling == nil, sequence == route.generatedKeyboardSequence else { return nil }

      return .init(metadata: sequence.meta, payload: .keyboardSequence(sequence))
    case let .windowSystem(command):
      guard let system = workflow.originalSystemAction, route.systemAction == system.kind,
            let action = SystemCommand.Action(rawValue: system.kind),
            action == .fillAllOpenWindows || action == .minimizeAllOpenWindows else { return nil }

      return .init(metadata: command.meta, payload: .originalSystem(action))
    default: return repeatableStep(steps[0], workflow: workflow)
    }
  }

  private static func nativeReplay(
    _ step: ConfigurationDocument.Workflow.ExecutionStep, workflow: ConfigurationDocument.Workflow,
  ) -> WorkflowRuntime.Step<Action>? {
    switch step {
    case let .navigation(action, metadata) where workflow.hasNativeImportedKeyboardAction:
      switch action {
      case .previousSpace, .lastFocusedWindow: return .init(metadata: metadata, payload: navigationAction(action))
      default: return nil
      }
    case let .windowFocus(kind, metadata) where workflow.hasNativeImportedKeyboardAction:
      guard kind == .moveFocusToPreviousWindowGlobal || kind == .moveFocusToPreviousWindowFront else { return nil }

      return .init(metadata: metadata, payload: .focus(kind))
    default: return nil
    }
  }

  private static func repeatableStep(
    _ step: ConfigurationDocument.Workflow.ExecutionStep, workflow: ConfigurationDocument.Workflow,
  ) -> WorkflowRuntime.Step<Action>? {
    guard workflow.hasOnlyRepeatableCommands else { return nil }

    switch step {
    case let .openNotification(meta): return .init(metadata: meta, payload: .notification(.openNotification))
    case let .dismissNotification(meta): return .init(metadata: meta, payload: .notification(.dismissNotification))
    case .menuBar:
      guard let menu = workflow.originalMenuBar else { return nil }

      return .init(metadata: menu.meta, payload: .originalMenuBar(menu))
    case .windowFocus:
      guard let focus = workflow.importedOriginalWindowFocus,
            let selection = ServiceWindowCommands.SavedFocus(focus.kind) else { return nil }

      return .init(metadata: focus.meta, payload: .originalWindowFocus(selection))
    default: return nil
    }
  }

  func permitsKeyboardReplay(_ id: String, in file: ConfigurationFile, bundle: String) -> Bool {
    if let route = cachedOriginalRoute(id, in: file) {
      return route.requiredModeID == nil && route.matchesScope(bundle)
    }
    return file.keyboardActivations().contains {
      $0.workflowID == id && $0.chord
        .modeID == nil && ($0.chord.bundleIdentifier == nil || $0.chord.bundleIdentifier == bundle)
        && !$0.excludedBundleIdentifiers.contains(bundle)
    }
  }

  static func makeSteps(
    _ supported: [ConfigurationDocument.Workflow.ExecutionStep], workflowID: String,
    reviewInlineShell: (String, String) throws(ServiceIPC.Failure) -> ApprovedInlineShell,
  ) throws(ServiceIPC.Failure) -> [WorkflowRuntime.Step<Action>] {
    try supported.map { step throws(ServiceIPC.Failure) in
      switch step {
      case let .appleScript(command):
        if case .path = command.source {
          let approval = try reviewInlineShell(workflowID, command.id)
          guard approval.review.compiledAppleScript != nil else { throw .unsupportedWorkflow }

          return .init(metadata: command.meta, payload: .appleScript(command, approval: approval))
        }
        return .init(metadata: command.meta, payload: .appleScript(command))
      case let .inlineJXA(command):
        let approval = try reviewInlineShell(workflowID, command.id)
        return try jxaStep(command, workflowID: workflowID, approval: approval)
      case let .literalInlineShell(command, ownerID, commandID):
        guard ownerID == workflowID else { throw .unsupportedWorkflow }

        let source: String = switch command.source {
        case let .inline(text), let .path(text): text
        }

        let approval = try reviewInlineShell(ownerID, commandID)
        guard !approval.review.isInlineJXA, source.utf8.elementsEqual(approval.review.source.utf8)
        else { throw .unsupportedWorkflow }

        return .init(metadata: command.meta, payload: .literalInlineShell(approval))
      case let .runWorkflow(command, child):
        let steps = try makeSteps(child, workflowID: command.workflowID, reviewInlineShell: reviewInlineShell)
        return .init(metadata: command.meta, payload: .runWorkflow(command.workflowID, steps: steps))
      default: return try ordinaryStep(step)
      }
    }
  }

  private static func jxaStep(
    _ command: Command.Script, workflowID: String, approval: ApprovedInlineShell,
  ) throws(ServiceIPC.Failure) -> WorkflowRuntime.Step<Action> {
    let review = approval.review
    guard review.isInlineJXA, review.binding == nil, review.workflowID == workflowID, review.commandID == command.id,
          command.kind == .appleScript(variant: .jxa), case let .inline(source) = command.source,
          source.utf8.elementsEqual(review.source.utf8) else { throw .unsupportedWorkflow }

    return .init(metadata: command.meta, payload: .inlineJXA(approval))
  }

  private static func ordinaryStep(
    _ step: ConfigurationDocument.Workflow.ExecutionStep,
  ) throws(ServiceIPC.Failure) -> WorkflowRuntime.Step<Action> {
    switch step {
    case let .windowFocus(action, metadata): return .init(metadata: metadata, payload: .focus(action))
    case let .windowTiling(command): return .init(metadata: command.meta, payload: .tiling(command.kind))
    case let .windowManagement(command): return .init(metadata: command.meta, payload: .management(command.kind))
    case let .windowTidy(command): return .init(metadata: command.meta, payload: .tidy(command))
    case let .windowSystem(command): return .init(metadata: command.meta, payload: .bulk(command.kind))
    case let .dock(action, metadata):
      let effect: SystemCommand.Action = switch action {
      case .applicationWindows: .applicationWindows
      case .missionControl: .missionControl
      case .showDesktop: .showDesktop
      }
      return .init(metadata: metadata, payload: .savedSystem(effect))
    default: return try systemStep(step)
    }
  }

  private static func systemStep(
    _ step: ConfigurationDocument.Workflow.ExecutionStep,
  ) throws(ServiceIPC.Failure) -> WorkflowRuntime.Step<Action> {
    switch step {
    case let .showNotificationCenter(metadata):
      .init(metadata: metadata, payload: .savedSystem(.showNotificationCenter))
    case let .navigation(action, metadata): .init(metadata: metadata, payload: Self.navigationAction(action))
    case let .dismissNotification(metadata): .init(
        metadata: metadata,
        payload: .notification(.dismissNotification),
      )
    case let .openNotification(metadata): .init(metadata: metadata, payload: .notification(.openNotification))
    case let .openNotificationDetails(metadata): .init(
        metadata: metadata,
        payload: .notification(.openNotificationDetails),
      )
    case let .inputSource(command): .init(metadata: command.meta, payload: .inputSource(command))
    case let .keyboardSequence(sequence): .init(metadata: sequence.meta, payload: .keyboardSequence(sequence))
    default: try inputStep(step)
    }
  }

  private static func inputStep(
    _ step: ConfigurationDocument.Workflow.ExecutionStep,
  ) throws(ServiceIPC.Failure) -> WorkflowRuntime.Step<Action> {
    switch step {
    case let .open(command):
      return .init(metadata: command.meta, payload: .open(command))
    case let .application(command):
      return .init(metadata: command.meta, payload: savedApplicationAction(command))
    case let .text(insertion):
      return .init(metadata: insertion.meta, payload: .text(insertion))
    case let .shortcut(command):
      guard let id = UUID(uuidString: command.shortcutIdentifier) else { throw .unsupportedWorkflow }

      return .init(metadata: command.meta, payload: .shortcut(id))
    case let .mouseClick(command):
      return .init(metadata: command.meta, payload: .mouseClick(command))
    case let .menuBar(command):
      return .init(metadata: command.meta, payload: .menuBar(command))
    case let .uiElement(command):
      return .init(metadata: command.meta, payload: .uiElement(command))
    case let .activateLastApplication(metadata):
      return .init(metadata: metadata, payload: .activateLastApplication)
    default: return try modeStep(step)
    }
  }

  private static func savedApplicationAction(_ command: Command.Application) -> Action {
    if command.action == .open { return .savedApplicationOpen(command) }

    return .application(command.action, bundleID: command.application.bundleIdentifier, modifiers: command.modifiers)
  }

  private static func modeStep(
    _ step: ConfigurationDocument.Workflow.ExecutionStep,
  ) throws(ServiceIPC.Failure) -> WorkflowRuntime.Step<Action> {
    switch step {
    case let .legacyUserMode(action, configurationID, modeID, metadata):
      let operation: LegacyUserModeState.Action = switch action {
      case .enable: .enable
      case .disable: .disable
      case .toggle: .toggle
      }
      return .init(
        metadata: metadata,
        payload: .legacyUserMode(operation, .init(configurationID: configurationID, modeID: modeID)),
      )
    default: throw .unsupportedWorkflow
    }
  }

  static func navigationAction(_ action: ConfigurationDocument.CommandRow.NavigationAction) -> Action {
    switch action {
    case let .openAppInSpace(bundleID): .application(.open, bundleID: bundleID, modifiers: [.switchSpace])
    case let .desktop(number): .space(.desktop(number))
    case let .moveWindowToDesktop(number): .moveWindowToDesktop(number)
    case let .nextSpace(wrap): .space(.adjacent(.next, wrap: wrap))
    case let .previousSpace(wrap): .space(.adjacent(.previous, wrap: wrap))
    case .backSpace: .space(.back)
    case let .lastFocusedWindow(acrossSpaces): .lastFocusedWindow(acrossSpaces: acrossSpaces)
    }
  }
}
