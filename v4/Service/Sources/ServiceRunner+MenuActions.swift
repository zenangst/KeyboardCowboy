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
  func pinnedUI(_ input: Input) async throws -> Result {
    var state = input.context.snapshot
    guard input.request.origin == .manual, let app = state.originalFrontmostApplication,
          app == input.frontmost, !secureInput(), hasAccessibility(),
          let window = try await focusedButtonWindow(app), window.id != 0, window.launchDate != nil,
          window.matches(app), app == frontmostApplication(), !secureInput(), hasAccessibility(),
          !input.request.steps.postsInput || canPost()
    else { throw ServiceRunner.RunFailure.buttonUnavailable }

    try Task.checkCancellation()
    try state.validateRun()
    try preflightFinalKey(input, state: &state)
    if input.step.metadata.id != input.request.steps.first?.metadata.id {
      guard state.lastStepChanged, state.buttonWindow == window
      else { throw ServiceRunner.RunFailure.buttonUnavailable }
    } else {
      guard state.buttonWindow == nil else { throw ServiceRunner.RunFailure.buttonUnavailable }

      state.buttonWindow = window
    }
    let changed: Bool
    switch input.step.payload {
    case let .keyboardSequence(sequence):
      changed = try await postKeyboard(sequence, state: state, requireOriginalFocus: true)
    case let .mouseClick(command):
      changed = try await pinnedClick(command, app, window.id)
    case let .menuBar(command):
      changed = try await pinnedMenu(command, app, window.id)
    case let .uiElement(command):
      changed = try await pressButton(command, app, window.id, nil)
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    guard changed else { throw ServiceRunner.RunFailure.buttonUnavailable }

    return complete(input.step, state: state, changed: true, output: input.step.metadata.name)
  }

  private func preflightFinalKey(_ input: Input, state: inout ServiceRunner.RunState) throws {
    guard case let .keyboardSequence(sequence) = input.request.steps.last?.payload else { return }

    if input.step.metadata.id == input.request.steps.first?.metadata.id {
      let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
      _ = try HostInput.resolveKeyboardSequence(sequence) {
        layout.keyCode(for: $0.label, expectedFixedCode: $0.expectedKeyCode)
      }
      state.finalKeyLayout = layout
    }
    guard state.finalKeyLayout?.isCurrent == true else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
  }

  private func pinnedMenu(
    _ command: Command.MenuBar, _ app: NSRunningApplication, _ id: CGWindowID,
  ) async throws -> Bool {
    guard command.application == nil else { throw ServiceIPC.Failure.unsupportedWorkflow }

    if let pickOriginalMenuBar { return try await pickOriginalMenuBar(command, app) }
    return try await MenuBar.pickOriginal(command.tokens, in: app, expectedWindowID: id, using: accessibility)
  }

  func pointer(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let state = input.context.snapshot
    let changed: Bool
    var output = ""
    switch step.payload {
    case let .mouseClick(command):
      changed = try await HostInput.postSavedMouseClick(command, to: state.originalFrontmostApplication)
      output = command.name
    case let .menuBar(command):
      changed = try await ServiceRunner.executeMenuBar(
        command, origin: request.origin, target: (state.keyboardTarget != nil, state.originalFrontmostApplication),
        runNamed: { try await MenuBar.executeManualInNamedApplication(command, using: accessibility) },
        runInOriginal: { try await MenuBar.executeManual(command, in: $0) },
      )
      output = command.name
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed, output: output)
  }

  func menu(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let context = input.context
    var state = input.context.snapshot
    let changed: Bool
    var output = ""
    guard case let .originalMenuBar(command) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    let first = step.metadata.id == request.steps.first?.metadata.id
    guard try await menuReady(request, first: first, state: state) else { return .init(context: context, output: "") }
    guard let target = state.keyboardTarget, target.matches(frontmostApplication()) else {
      throw MenuBar.ManualSelectionError.frontmostTargetChanged
    }

    try await prepareMenu(command, request: request, first: first, target: target, state: &state)
    guard try await checkSearch(input, first: first, target: target, state: &state) else {
      state.lastStepChanged = false
      return .init(snapshot: state, output: "")
    }

    if let pickOriginalMenuBar {
      changed = try await pickOriginalMenuBar(command, target.application)
    } else {
      changed = try await MenuBar.pickOriginal(command.tokens, in: target.application, using: accessibility)
    }
    output = command.name
    return complete(step, state: state, changed: changed, output: output)
  }

  private func menuReady(_ request: Request, first: Bool, state: ServiceRunner.RunState) async throws -> Bool {
    if !first, !state.lastStepChanged, !state.concurrentHandoff, state.checkSelectionSearch == nil {
      switch request.steps.first?.payload {
      case .launchForHandoff: break

      case let .originalMenuBar(lead) where request.steps.count == 2 && lead.namedPath == [
        "View",
        "Show Toolbar",
      ]:
        // An already-visible toolbar satisfies the prerequisite without a menu pick.
        guard let target = state.keyboardTarget, hasAccessibility(),
              try await toolbarVisible(target.application.processIdentifier),
              !Task.isCancelled, hasAccessibility(), state.handoffIsCurrent?() == true
        else { return false }

      default: return false
      }
    }
    return true
  }

  private func prepareMenu(
    _ command: Command.MenuBar, request: Request, first: Bool, target: ServiceRunner.RunState.Target,
    state: inout ServiceRunner.RunState,
  ) async throws {
    try await prepareSelection(request, first: first, target: target, state: &state)
    if first, case let .uiElement(button) = request.steps.last?.payload {
      guard let expected = state.matchedWindowID,
            !secureInput() else { throw ServiceRunner.RunFailure.buttonUnavailable }

      if button.role == .wildcard {
        guard let title = command.namedPath?.last, hasAccessibility(),
              let press = try await captureTab(target.application, expected, title)
        else { throw ServiceRunner.RunFailure.buttonUnavailable }

        state.pressTab = press
      } else if try await !sheetFree(target.application.processIdentifier, expected) {
        throw ServiceRunner.RunFailure.buttonUnavailable
      }
      guard !Task.isCancelled, !secureInput(), hasAccessibility(), state.handoffIsCurrent?() == true,
            target.matches(frontmostApplication()) else { throw ServiceRunner.RunFailure.buttonUnavailable }
    }
    if first, state.concurrentHandoff, case .keyboardSequence = request.steps.last?.payload {
      guard let window = try await focusedButtonWindow(target.application), window.id != 0,
            window.matches(target.application),
            !Task.isCancelled, canPost(), hasAccessibility(), state.handoffIsCurrent?() == true,
            target.matches(frontmostApplication()) else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      state.buttonWindow = window
    }
  }

  private func prepareSelection(
    _ request: Request, first: Bool, target: ServiceRunner.RunState.Target, state: inout ServiceRunner.RunState,
  ) async throws {
    if request.steps.count == 4, case .keyboardSequence = request.steps.last?.payload {
      guard !secureInput(), hasAccessibility(), canPost() else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      if first {
        state.checkSelectionSearch = try await captureSelectionSearch(target.application.processIdentifier)
        guard !Task.isCancelled, state.handoffIsCurrent?() == true, target.matches(frontmostApplication()),
              !secureInput(), hasAccessibility(),
              canPost() else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
      }
      guard let check = state.checkSelectionSearch, try await check(state.changed),
            !Task.isCancelled, state.handoffIsCurrent?() == true, target.matches(frontmostApplication()),
            !secureInput(), hasAccessibility(), canPost() else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
    }
  }

  private func checkSearch(
    _ input: Input, first: Bool, target: ServiceRunner.RunState.Target, state: inout ServiceRunner.RunState,
  ) async throws -> Bool {
    let step = input.step
    let request = input.request
    let searchStep = request.steps.count == 4 ? request.steps[2] : request.steps.last
    if case let .searchFieldText(value) = searchStep?.payload {
      let previous = state.searchFocus
      let captureSelection = state.concurrentHandoff
      let finishing = step.metadata.id == request.steps.last?.metadata.id
      state.searchFocus = try await accessibility
        .withApplication(processIdentifier: target.application.processIdentifier) { session in
          guard !IsSecureEventInputEnabled(), let window = try session.focusedWindow() else { return nil }

          if first { return try session.textFocus(
            in: window,
            capturingSelection: captureSelection,
            isCurrent: ServiceRunner.searchAccessIsCurrent,
          ) }
          guard let previous else { return nil }

          if finishing { return try session.matchesSearchValue(
            value,
            focus: previous,
            isCurrent: ServiceRunner.searchAccessIsCurrent,
          ) ? previous : nil }
          return try session.matchesTextFocus(previous, in: window) ? previous : nil
        }
      guard state.searchFocus != nil, canPost(), hasAccessibility(), state.handoffIsCurrent?() == true,
            target.matches(frontmostApplication()),
            !IsSecureEventInputEnabled()
      else { return false }
    }
    return true
  }

  func predicate(_ input: Input) async throws -> Result {
    let step = input.step
    let state = input.context.snapshot
    let changed: Bool
    guard case let .buttonPredicate(predicate) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }
    guard let target = state.keyboardTarget, let window = state.matchedWindowID,
          hasAccessibility(), state.handoffIsCurrent?() == true, target.matches(frontmostApplication()),
          try await pressPredicate(predicate, target.application, window)
    else { throw ServiceRunner.RunFailure.buttonUnavailable }

    changed = true
    return complete(step, state: state, changed: changed)
  }

  func button(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let frontmost = input.frontmost
    var state = input.context.snapshot
    let changed: Bool
    var output = ""
    guard case let .uiElement(command) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    if case .originalMenuBar = request.steps.first?.payload {
      try await pressAfterMenu(command, state: state)
      changed = true
    } else if request.steps.count == 1, state.matchedWindowID == nil {
      changed = try await HostInput.pressSavedUIElement(command, in: state.originalFrontmostApplication)
    } else {
      guard let app = state.originalFrontmostApplication, app == frontmost,
            command
              .role != .staticText || (request.steps.count == 1 && state.matchedWindowID != nil && canPost())
      else {
        throw ServiceRunner.RunFailure.buttonUnavailable
      }

      if state.buttonWindow == nil || state.matchedWindowID != nil {
        state.buttonWindow = try await focusedButtonWindow(app)
      }
      try Task.checkCancellation()
      try state.validateRun()
      if let expected = state.matchedWindowID {
        guard state.handoffIsCurrent?() == true else { throw ServiceRunner.RunFailure.staleConfiguration }
        guard state.buttonWindow?.id == expected else { throw ServiceRunner.RunFailure.buttonUnavailable }
      }
      guard let window = state.buttonWindow, window.launchDate != nil, window.matches(app),
            app == frontmostApplication(),
            try await pressButton(command, app, window.id, state.textSearch)
      else { throw ServiceRunner.RunFailure.buttonUnavailable }

      changed = true
    }
    output = command.name
    return complete(step, state: state, changed: changed, output: output)
  }

  private func pressAfterMenu(_ command: Command.UIElement, state: ServiceRunner.RunState) async throws {
    guard state.lastStepChanged, let target = state.keyboardTarget, let expected = state.matchedWindowID,
          target.matches(frontmostApplication()), hasAccessibility(), state.handoffIsCurrent?() == true,
          !secureInput() else { throw ServiceRunner.RunFailure.buttonUnavailable }

    if command.role == .wildcard {
      guard let press = state.pressTab,
            try await press(command.value) else { throw ServiceRunner.RunFailure.buttonUnavailable }
    } else if try await !pressSheetButton(command, target.application, expected) {
      throw ServiceRunner.RunFailure.buttonUnavailable
    }
  }

  func lastApp(_ input: Input) async throws -> Result {
    let step = input.step
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    var output = ""
    guard case .activateLastApplication = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    changed = try await previousWindowFocus.activateLastApplication(from: frontmost)
    output = step.metadata.name
    return complete(step, state: state, changed: changed, output: output)
  }
}
