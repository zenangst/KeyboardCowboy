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
  static func hideOriginal(
    _ command: Command.Application,
    running: [NSRunningApplication],
    frontmost: NSRunningApplication?,
  ) -> Bool {
    let targets = running.filter { !$0.isTerminated }
    let path = URL(fileURLWithPath: command.application.path).resolvingSymlinksInPath().path
    guard command.action == .hide, let frontmost, frontmost == NSWorkspace.shared.frontmostApplication,
          targets.count == 1, let target = targets.first, target.launchDate != nil,
          target.bundleIdentifier == command.application.bundleIdentifier, !target.isHidden,
          target.bundleURL?.resolvingSymlinksInPath().path == path, !Task.isCancelled else { return false }

    if frontmost != target { frontmost.activate(options: []) }
    return target.hide()
  }

  func start() { previousWindowFocus.start() }

  func switchLastApp(
    _ id: String,
    from source: NSRunningApplication,
    expected: NSRunningApplication?,
  ) async -> KeyboardActivation.Peek.Pressed? {
    guard let session = workflowSession, !configurationReloadFailed, let file = configuration?.file,
          let workflow = try? file.workflowForRun(id, throughTrigger: true), let route = workflow.importedKeyboardRoute,
          route.peeksLastApplication, cachedOriginalRoute(id, in: file) == route,
          let bundle = (expected ?? source).bundleIdentifier, route.matchesScope(bundle) else { return nil }

    let revision = configurationRevision
    do {
      try await runGate.acquire(.rejectIfBusy)
      defer { runGate.release() }
      guard session == workflowSession, revision == configurationRevision, !runGate.isStopped, !Task.isCancelled,
            CGPreflightListenEventAccess(), hasAccessibility(), !IsSecureEventInputEnabled(),
            KeyboardActivation.Peek.sameApplication(source, frontmostApplication()),
            let target = previousWindowFocus.previousRunningApplication(relativeTo: source),
            expected.map({ KeyboardActivation.Peek.sameApplication($0, target) }) ?? true,
            try await previousWindowFocus.activateLastApplication(from: source, expected: target) else { return nil }

      return .init(target: target, previous: source)
    } catch { return nil }
  }

  func pressPeek(
    _ command: Command.Application,
    from source: NSRunningApplication,
  ) async -> KeyboardActivation.Peek.Pressed? {
    guard let workflowSession else { return nil }

    let workspace = NSWorkspace.shared
    let id = command.application.bundleIdentifier
    do {
      try await runGate.acquire(.rejectIfBusy)
      defer { runGate.release() }
      guard self.workflowSession == workflowSession, !Task.isCancelled, !runGate.isStopped,
            CGPreflightListenEventAccess(), AXIsProcessTrusted(),
            !IsSecureEventInputEnabled(),
            KeyboardActivation.Peek.sameApplication(source, workspace.frontmostApplication)
      else { return nil }

      let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
      guard running.count <= 1, running.isEmpty || !command.modifiers.contains(.onlyIfNotRunning)
      else { return nil }

      let previous = if source.bundleIdentifier == id {
        previousWindowFocus.previousRunningApplication(relativeTo: source)
      } else {
        source
      }
      var modifiers = command.modifiers
      if command.application.metadata.isElectron { modifiers.insert(.waitForAppToLaunch) }
      let target = try await HostOpen.launchApplication(bundleID: id, modifiers: modifiers)
      guard !Task.isCancelled, target.bundleIdentifier == id, target.launchDate != nil, !target.isTerminated,
            running.first.map({ KeyboardActivation.Peek.sameApplication($0, target) }) ?? true
      else { return nil }

      // Launch Services can return before the activation is visible in NSWorkspace.
      for attempt in 0 ... 6 {
        let frontmost = workspace.frontmostApplication
        if KeyboardActivation.Peek
          .sameApplication(target, frontmost) { return .init(target: target, previous: previous) }
        guard attempt < 6, KeyboardActivation.Peek.sameApplication(source, frontmost) else { return nil }

        try await Task.sleep(for: .milliseconds(30))
      }
      return nil
    } catch {
      log.debug("Peek press did not complete: \(String(describing: error), privacy: .private)")
      return nil
    }
  }

  func releasePeek(_ command: Command.Application, pressed: KeyboardActivation.Peek.Pressed) async {
    guard !command.modifiers.contains(.onlyIfNotRunning) else { return }

    do { try await runGate.acquire(.rejectIfBusy) } catch { return }
    defer { runGate.release() }
    let stageManager = UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") == true
    guard !Task.isCancelled, !runGate.isStopped, CGPreflightListenEventAccess(), AXIsProcessTrusted(),
          !IsSecureEventInputEnabled(),
          KeyboardActivation.Peek.sameApplication(pressed.target, NSWorkspace.shared.frontmostApplication)
    else { return }

    // Apply the release policy to these exact running instances. Re-opening by
    // bundle ID could relaunch a previous app or hide another copy of the target.
    if stageManager {
      if let previous = pressed.previous, !previous.isTerminated, previous.launchDate != nil {
        previous.activate(from: pressed.target, options: [])
      }
    } else {
      pressed.target.hide()
    }
  }
}
