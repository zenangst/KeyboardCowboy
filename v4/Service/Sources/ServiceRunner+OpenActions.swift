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
  func open(_ input: Input) async throws -> Result {
    let step = input.step
    let context = input.context
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    var output = ""
    switch step.payload {
    case let .originalHide(command):
      let running = NSRunningApplication
        .runningApplications(withBundleIdentifier: command.application.bundleIdentifier)
      changed = ServiceRunner.hideOriginal(command, running: running, frontmost: frontmost)
    case let .originalOpen(command):
      try await openOriginalDestination(command)
      changed = true
      output = command.name.isEmpty ? command.path : command.name
    case let .open(command):
      let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
      let resolved = try ServiceWorkflowValues.resolve(command, variables: variables)
      if try HostOpen.reuseSafariTab(for: command, url: resolved.url) {
        changed = true
      } else {
        changed = try await openDestination(resolved.url, command.application?.bundleIdentifier)
      }
      output = resolved.output
    case let .openDestination(url, bundleID):
      changed = try await openDestination(url, bundleID)
    case let .originalApplication(url, bundleID):
      let command = Command.Application(id: step.metadata.id, application: .init(
        bundleIdentifier: bundleID, bundleName: url.deletingPathExtension().lastPathComponent, path: url.path,
      ))
      changed = try await opening(command, input) { try await openOriginalApplication(url, bundleID) }
    case .originalApplicationOpen:
      return try await applicationOpen(input)
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed, output: output)
  }

  func wrapper(_ input: Input) async throws -> Result {
    let step = input.step
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    switch step.payload {
    case let .wrapperOpen(review):
      guard let current = state.handoffIsCurrent,
            let source = state.keyboardTarget else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      changed = try await review.perform(
        inventory: .init(registrations: modeHost.registrations, running: modeHost.running),
        current: {
          current() && hasAccessibility() && canPost() && !secureInput()
        }, sourceFocused: { source.matches(frontmostApplication()) }, focus: { process in
          switch try await ApplicationSpaceOpen.focusExistingWindowOutcome(
            bundleID: review.identifier, from: frontmost, using: spaces, history: previousWindowFocus,
            accessibility: accessibility,
            validate: {
              ModeLaunchHost
                .process($0) == process && current() && hasAccessibility() && canPost() && !secureInput()
            },
          ) {
          case .confirmed: true
          case .notAttempted: nil
          case .unconfirmed: throw ApplicationSpaceOpen.Failure.windowNotFocused
          }
        },
        open: modeHost.open,
      )
    case let .relocatedOpen(review):
      guard review.isCurrent(registrations: modeHost.registrations, running: modeHost.running),
            state.handoffIsCurrent?() == true, state.keyboardTarget?.matches(frontmostApplication()) == true,
            hasAccessibility(), canPost(), !secureInput() else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      changed = try await openOriginalApplication(
        URL(filePath: review.command.application.path),
        review.command.application.bundleIdentifier,
      )
    default: throw ServiceIPC.Failure.unsupportedWorkflow
    }
    return complete(step, state: state, changed: changed)
  }

  func launch(_ input: Input) async throws -> Result {
    let step = input.step
    let request = input.request
    let frontmost = input.frontmost
    var state = input.context.snapshot
    let changed: Bool
    guard case let .launchForHandoff(command) = step.payload else { throw ServiceIPC.Failure.unsupportedWorkflow }

    let id = command.application.bundleIdentifier
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
    guard let frontmost, state.keyboardTarget != nil, running.count <= 1
    else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
    guard ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: false) else {
      report(ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: false), input)
      throw ServiceRunner.RunFailure.keyboardTargetChanged
    }

    let reopensForKeys = if case .keyboardSequence = request.steps.last?.payload { true } else { false }
    if reopensForKeys {
      guard running.first == frontmost,
            frontmost.bundleURL?.resolvingSymlinksInPath().path == URL(filePath: command.application.path)
              .resolvingSymlinksInPath()
              .path,
            let window = try await focusedButtonWindow(frontmost), window.matches(frontmost),
            state.handoffIsCurrent?() == true,
            state.keyboardTarget?.matches(frontmostApplication()) == true
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      state.buttonWindow = window
    }

    let opened = try await openHandoff(command, running: running, frontmost: frontmost, input: input)
    try await verifyHandoff(opened, command: command, running: running, frontmost: frontmost, input: input)
    state.keyboardTarget = .init(application: opened)
    changed = reopensForKeys
    return complete(step, state: state, changed: changed)
  }

  private func verifyHandoff(
    _ opened: NSRunningApplication, command: Command.Application, running: [NSRunningApplication],
    frontmost: NSRunningApplication, input: Input,
  ) async throws {
    let id = command.application.bundleIdentifier
    guard opened.bundleIdentifier == id, opened.launchDate != nil,
          running.first.map({ KeyboardActivation.Peek.sameApplication($0, opened) }) ?? true
    else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

    // Launch Services may return before focus moves. Never follow an unrelated focus change.
    for _ in 0 ..< 20 {
      try Task.checkCancellation()
      let current = frontmostApplication()
      if opened.isFinishedLaunching, KeyboardActivation.Peek.sameApplication(opened, current) { break }
      guard !opened.isTerminated, KeyboardActivation.Peek.sameApplication(frontmost, current) ||
        KeyboardActivation.Peek.sameApplication(opened, current)
      else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

      try await Task.sleep(for: .milliseconds(50))
    }
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
    guard matches.count == 1, opened.isFinishedLaunching, KeyboardActivation.Peek.sameApplication(opened, matches.first)
    else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

    let current = frontmostApplication()
    let isFocused = KeyboardActivation.Peek.sameApplication(opened, current)
    guard isFocused,
          ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: false)
    else {
      let sourceStillFocused = !isFocused && KeyboardActivation.Peek.sameApplication(frontmost, current)
      if sourceStillFocused, ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: false) {
        report(.activation(command), input)
      }
      throw ServiceRunner.RunFailure.keyboardTargetChanged
    }
  }

  private func openHandoff(
    _ command: Command.Application, running: [NSRunningApplication], frontmost: NSRunningApplication,
    input: Input,
  ) async throws -> NSRunningApplication {
    let state = input.context.snapshot
    let id = command.application.bundleIdentifier
    let opened: NSRunningApplication
    if let launchForMenu {
      opened = try await opening(command, input) { try await launchForMenu(command) }
    } else {
      let switchSpace = command.modifiers.contains(.switchSpace)
      let outcome: ApplicationSpaceOpen.FocusOutcome = if switchSpace, let existing = running.first {
        try await ApplicationSpaceOpen.focusExistingWindowOutcome(
          bundleID: id, from: frontmost, using: spaces, history: previousWindowFocus,
          accessibility: accessibility,
          validate: { KeyboardActivation.Peek.sameApplication(existing, $0) && ServiceRunner.hasSavedApplication(
            command,
            requiresRegisteredURL: false,
          ) },
        )
      } else { .notAttempted }
      switch outcome {
      case .confirmed:
        guard let existing = running.first else { throw ServiceRunner.RunFailure.keyboardTargetChanged }

        opened = existing
      case .unconfirmed: throw ApplicationSpaceOpen.Failure.windowNotFocused
      case .notAttempted:
        try Task.checkCancellation()
        try state.validateRun()
        guard state.keyboardTarget?.matches(frontmostApplication()) == true
        else { throw ServiceRunner.RunFailure.keyboardTargetChanged }
        guard ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: false) else {
          report(ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: false), input)
          throw ServiceRunner.RunFailure.keyboardTargetChanged
        }

        opened = try await opening(command, input) {
          try await HostOpen.launchApplication(
            bundleID: id,
            modifiers: command.modifiers,
            savedURL: URL(filePath: command.application.path),
          )
        }
      }
    }
    return opened
  }

  func applicationOpen(_ input: Input) async throws -> Result {
    let step = input.step
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    guard case let .originalApplicationOpen(command, requiresRegisteredURL) = step.payload
    else { throw ServiceIPC.Failure.unsupportedWorkflow }
    guard ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL) else {
      report(ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: requiresRegisteredURL), input)
      throw ServiceIPC.Failure.unsupportedWorkflow
    }

    let target = command.application
    let url = URL(filePath: target.path)
    changed = try await ApplicationSpaceOpen.perform(focus: {
      guard command.modifiers.contains(.switchSpace), command.modifiers.isDisjoint(with: [
        .background,
        .hidden,
        .onlyIfNotRunning,
      ]) else { return .notAttempted }

      return try await ApplicationSpaceOpen.focusExistingWindowOutcome(
        bundleID: target.bundleIdentifier, from: frontmost, using: spaces, history: previousWindowFocus,
        accessibility: accessibility, standaloneOpen: state.standaloneApplicationOpen,
        beforeSubmitting: state.optedInSubmissionCheck,
        onFocusFailure: focusFailureReporter(command, input), validate: { _ in
          (!state.standaloneApplicationOpen || (try? state.validateRun()) != nil) &&
            ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL)
        },
      )
    }, fallbackAuthorized: command.action == .open, fallback: {
      try state.validateRun()
      guard ServiceRunner.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL) else {
        report(ApplicationOpenFailure.unavailable(command, requiresRegisteredURL: requiresRegisteredURL), input)
        throw ServiceRunner.RunFailure.keyboardTargetChanged
      }

      return try await opening(command, input) {
        if command.modifiers == [.switchSpace] {
          return try await openOriginalApplication(url, target.bundleIdentifier)
        }
        return try await openSavedApplication(command)
      }
    })
    return complete(step, state: state, changed: changed)
  }

  func savedApplicationOpen(_ input: Input) async throws -> Result {
    let step = input.step
    let state = input.context.snapshot
    guard case let .savedApplicationOpen(saved, pin) = step.payload else {
      throw ServiceIPC.Failure.unsupportedWorkflow
    }

    var command = saved
    if let pin {
      let app = command.application
      command.application = .init(
        bundleIdentifier: app.bundleIdentifier, bundleName: app.bundleName, displayName: app.displayName,
        path: pin.url.path,
      )
      command.application.metadata = app.metadata
    }
    let inventory = modeHost.savedOpenInventory
    let changed = try await ApplicationSpaceOpen.perform(focus: {
      guard command.modifiers.contains(.switchSpace), command.modifiers.isDisjoint(with: [
        .background, .hidden, .onlyIfNotRunning,
      ]) else { return .notAttempted }

      try state.validateRun()
      let id = command.application.bundleIdentifier
      guard let running = modeHost.runningForSavedOpen([id]), running.count <= 1,
            inventory.matchesSavedApplication(command, pin: pin, candidate: running.first)
      else {
        report(savedOpenUnavailable(command), input)
        throw ServiceRunner.RunFailure.keyboardTargetChanged
      }
      guard let expected = running.first else { return .notAttempted }

      return try await ApplicationSpaceOpen.focusExistingWindowOutcome(
        bundleID: id, from: input.frontmost, using: spaces,
        history: previousWindowFocus, accessibility: accessibility,
        standaloneOpen: state.standaloneApplicationOpen, beforeSubmitting: state.optedInSubmissionCheck,
        onFocusFailure: focusFailureReporter(command, input),
        validate: { app in
          (try? state.validateRun()) != nil &&
            modeHost.matchesSavedOpenFocus(app, expected: expected, command: command, pin: pin)
        },
      )
    }, fallbackAuthorized: true, fallback: {
      try state.validateRun()
      guard inventory.matchesSavedApplication(command, pin: pin) else {
        report(savedOpenUnavailable(command), input)
        throw ServiceRunner.RunFailure.keyboardTargetChanged
      }

      return try await opening(command, input) { try await openSavedApplication(command) }
    })
    return complete(step, state: state, changed: changed)
  }

  func reviewedScriptAppOpen(_ input: Input) async throws -> Result {
    let step = input.step
    var state = input.context.snapshot
    guard case let .reviewedScriptAppOpen(command) = step.payload else {
      throw ServiceIPC.Failure.unsupportedWorkflow
    }

    let id = command.application.bundleIdentifier
    let before = modeHost.snapshotForSavedOpen(id)
    try Task.checkCancellation()
    try state.validateRun()
    guard let running = modeHost.running([id]), running.count <= 1,
          before.matchesSavedApplication(command, candidate: running.first)
    else {
      throw ServiceRunner.RunFailure.keyboardTargetChanged
    }

    let receipt = try await opening(command, input) { try await modeHost.openReviewedApplication(command) }
    try Task.checkCancellation()
    try state.validateRun()
    guard let process = receipt.process, running.first.map({ $0 == process }) ?? true,
          before.matchesSavedApplication(command, candidate: process),
          modeHost.applicationInventory.matchesSavedApplication(command, candidate: process)
    else {
      throw ServiceRunner.RunFailure.keyboardTargetChanged
    }

    state.reviewedAppProcess = process
    return complete(step, state: state, changed: receipt.changed)
  }

  func application(_ input: Input) async throws -> Result {
    let step = input.step
    let frontmost = input.frontmost
    let state = input.context.snapshot
    let changed: Bool
    guard case let .application(action, bundleID, modifiers) = step.payload
    else { throw ServiceIPC.Failure.unsupportedWorkflow }

    func validateOpen() throws {
      try state.validateRun()
      guard modeHost.registrations(bundleID).count == 1 else {
        throw ServiceRunner.RunFailure.keyboardTargetChanged
      }
    }

    if action == .open, modifiers.contains(.switchSpace), modifiers.isDisjoint(with: [
      .background,
      .hidden,
      .onlyIfNotRunning,
    ]) {
      try validateOpen()
      changed = try await ApplicationSpaceOpen.perform(focus: {
        try await ApplicationSpaceOpen.focusExistingWindowOutcome(
          bundleID: bundleID, from: frontmost, using: spaces, history: previousWindowFocus,
          accessibility: accessibility, standaloneOpen: state.standaloneApplicationOpen,
          beforeSubmitting: state.optedInSubmissionCheck,
          validate: { _ in (try? validateOpen()) != nil },
        )
      }, fallbackAuthorized: true, fallback: {
        try validateOpen()
        return try await runApplication(action, bundleID, modifiers)
      })
    } else {
      if action == .open { try validateOpen() }
      changed = try await runApplication(action, bundleID, modifiers)
    }
    return complete(step, state: state, changed: changed)
  }
}
