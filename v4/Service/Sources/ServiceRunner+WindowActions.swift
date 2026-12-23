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
  func windows(_ input: Input) async throws -> Result {
    let step = input.step
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    switch step.payload {
    case let .focus(kind):
      changed = try await windows.runFocus(
        kind,
        in: kind.isStageCycle ? state.originalFrontmostApplication : frontmost,
      )
    case let .originalWindowFocus(kind):
      guard let app = state.originalFrontmostApplication else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      changed = try await runOriginalWindowFocus(kind, app)
    case let .tiling(kind): changed = try await windows.runTiling(
        kind,
        in: frontmost,
        expectedWindowID: state.matchedWindowID,
      )
    case let .management(kind):
      changed = try await windows.runManagement(kind, in: frontmost, expectedWindowID: state.matchedWindowID)
    case let .resizeChain(kinds):
      guard let window = state.matchedWindowID, let app = frontmost,
            try await resizeChain(kinds, app, window),
            state.keyboardTarget?.matches(frontmostApplication()) == true
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      changed = true
    case let .tidy(command): changed = try await windows.runTidy(
        command,
        in: frontmost,
        expectedWindowID: state.matchedWindowID,
      )
    case let .bulk(kind): changed = try await windows.runBulk(kind)
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed)
  }

  private func workflowApplications(_ input: Input) throws -> [Command.Application] {
    let state = input.context.snapshot
    guard case .savedSystem = input.step.payload, input.request.origin == .manual,
          let file = state.savedFile else { throw ServiceIPC.Failure.unsupportedWorkflow }

    try Task.checkCancellation()
    try state.validateRun()
    // The last enabled application selects the display, even when it isn't protected.
    return try file.workflowForRun(input.request.workflowID).commands.compactMap { row in
      guard row.isEffectivelyEnabled, case let .application(command) = row.content else { return nil }

      return command
    }
  }

  func system(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    var state = input.context.snapshot
    let changed: Bool
    var output = ""
    switch step.payload {
    case let .savedSystem(action), let .originalSystem(action), let .notification(action):
      if step.payload.usesAppleScript { try validateAppleScript(state) }
      let applications = action == .hideAllApps ? try workflowApplications(input) : []
      let completion = try await runSavedSystemAction(action, applications)
      if step.payload.usesAppleScript { try validateAppleScript(state) }
      switch completion {
      case .invoked, .applicationOpenCompleted: state.invokedSystemAction = true
      case .noPreviousApplication, .noDismissibleNotification, .noOpenableNotification: break
      }
      // Invocation is enough for IPC success, not proof of a visible change.
      changed = false
      output = if case .notification = step.payload { "" } else { step.metadata.name }
    case let .legacyUserMode(action, key):
      guard request.origin == .manual, let apply = state.applyLegacyUserMode else {
        throw ServiceIPC.Failure.unsupportedWorkflow
      }

      let result = try apply(action, key)
      changed = result.changed
      output = ServiceWorkflowValues.legacyUserModeOutput(
        action,
        name: step.metadata.name,
        isEnabled: result.isEnabled,
      )
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed, output: output)
  }

  func spacesAction(_ input: Input) async throws -> Result {
    let step = input.step
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    switch step.payload {
    case let .space(navigation):
      changed = try await spaces.move(navigation) {
        RunDiagnostics.active?.record("space swipePosted")
      }
    case let .moveWindowToDesktop(number):
      guard let target = try await WindowFocusTarget.focused(in: frontmost, using: accessibility),
            try await spaces.moveWindow(target.id, toDesktop: number, dragPoint: { frame, mode in
              try await target.dragPoint(in: frame, mode: mode, using: accessibility)
            }) else { return complete(step, state: state, changed: false) }
      guard try await target.focus(using: accessibility) else { throw ServiceRunner.RunFailure.movedWindowNotFocused }

      changed = true
    case let .lastFocusedWindow(acrossSpaces): changed = try await previousWindowFocus.run(
        using: spaces,
        acrossSpaces: acrossSpaces,
      )
    case let .inputSource(command):
      changed = try await layouts.selectInputSource(command)
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed)
  }

  func keyboard(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let state = input.context.snapshot
    let changed: Bool
    guard case let .keyboardSequence(sequence) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    let requiresWindow = switch request.steps.first?.payload {
    case .launchForHandoff: true
    case .originalMenuBar: state.concurrentHandoff
    default: false
    }
    if requiresWindow {
      guard let app = state.originalFrontmostApplication, let window = state.buttonWindow,
            try await focusedButtonWindow(app) == window,
            !Task.isCancelled, canPost(), hasAccessibility(), state.handoffIsCurrent?() == true,
            state.keyboardTarget?.matches(frontmostApplication()) == true
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
    }
    changed = try await postKeyboard(sequence, state: state, requireOriginalFocus: state.handoffIsCurrent != nil)
    return complete(step, state: state, changed: changed)
  }

  func postKeyboard(
    _ sequence: Command.KeyboardSequence, state: ServiceRunner.RunState, requireOriginalFocus: Bool,
  ) async throws -> Bool {
    let app = state.originalFrontmostApplication
    if let postKeyboardSequence { return try await postKeyboardSequence(sequence, state.keystrokeDelivery, app) }
    return try await HostInput.postKeyboardSequence(
      sequence, delivery: state.keystrokeDelivery, to: app, using: poster, requireOriginalFocus: requireOriginalFocus,
      pinnedLayout: state.finalKeyLayout,
    )
  }

  func tiling(_ input: Input) async throws -> Result {
    let step = input.step
    let state = input.context.snapshot
    let changed: Bool
    switch step.payload {
    case let .menuAndTileNewWindow(menu, kind):
      guard let target = state.keyboardTarget, let current = state.handoffIsCurrent,
            let action = WindowTiling.Action(rawValue: kind.rawValue)
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      changed = try await WindowTilingNewWindow.openAndTile(
        action,
        in: target.application,
        accessibility: accessibility,
        isCurrent: {
          current() && target.matches(frontmostApplication())
        },
        dispatch: {
          try await MenuBar.pickOriginal(menu.tokens, in: target.application, using: accessibility)
        },
      )
    case let .openAndTileNewWindow(sequence, kind):
      guard let app = state.originalFrontmostApplication else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      changed = try await runNewWindowTiling(sequence, kind, app, state.keystrokeDelivery)
    case let .originalKeyTap(key):
      try HostInput.postKeyboardPair(
        key.code, CGEventFlags(rawValue: key.flags), delivery: state.keystrokeDelivery,
        to: state.originalFrontmostApplication, using: poster,
      )
      changed = true
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed)
  }
}
