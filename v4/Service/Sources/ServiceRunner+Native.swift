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
  struct ReviewedAppOpenReceipt {
    let changed: Bool
    let process: GuardedApplicationLaunch.Process?
  }

  @MainActor struct Native {
    let openEditor: @MainActor () async throws -> Void
    let previousWindowFocus: PreviousWindowFocus
    let accessibility = AccessibilitySystem.Client()
    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
    )
    func focusedButtonWindow(_ app: NSRunningApplication) async throws -> WindowFocusTarget? {
      try await WindowFocusTarget.focused(in: app, using: accessibility)
    }

    func runApplication(
      _ action: Command.Application.Action, _ bundle: String, _ modifiers: Set<Command.Application.Modifier>,
    ) async throws -> Bool {
      try await HostOpen.runApplication(action, bundleID: bundle, modifiers: modifiers, openEditor: openEditor)
    }

    func openOriginalDestination(_ command: Command.Open) async throws {
      let originalOpen = HostOpen(
        hostBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.zenangst.Keyboard-Cowboy",
        hostBundleURL: Bundle.main.bundleURL,
        openHost: { try? await openEditor() },
      )
      try await originalOpen.run(command, resolvedPath: command.path, checkCancellation: true)
    }

    func openDestination(_ url: URL, _ bundleID: String?) async throws -> Bool {
      func open() async throws -> Bool {
        try await HostOpen.openLiteral(url, in: bundleID, openEditor: openEditor)
      }

      if let bundleID, SafariWebAppOpen.applies(to: url, bundleID: bundleID) {
        return try await SafariWebAppOpen.deliver(
          url, bundleID: bundleID, history: previousWindowFocus, accessibility: accessibility, open: open,
        )
      }
      return try await open()
    }

    func runNewWindowTiling(
      _ sequence: Command.KeyboardSequence, _ kind: Command.WindowTiling.Kind, _ app: NSRunningApplication,
      _ delivery: HostInput.KeystrokeDelivery,
    ) async throws -> Bool {
      guard let action = WindowTiling.Action(rawValue: kind.rawValue) else { return false }

      return try await WindowTilingNewWindow.openAndTile(action, in: app, accessibility: accessibility) {
        try await HostInput.postKeyboardSequence(sequence, delivery: delivery, to: app, using: poster)
      }
    }

    func openSavedApplication(_ command: Command.Application) async throws -> Bool {
      try await HostOpen.runApplication(
        .open, bundleID: command.application.bundleIdentifier, modifiers: command.modifiers,
        savedURL: URL(filePath: command.application.path), openEditor: openEditor,
      )
    }

    static func openReviewedApplication(_ command: Command.Application) async throws -> ReviewedAppOpenReceipt {
      try Task.checkCancellation()
      let id = command.application.bundleIdentifier
      if command.modifiers.contains(.onlyIfNotRunning) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
        guard running.count <= 1 else { throw HostOpen.LiteralError.multipleAppInstances }

        if let app = running.first { return .init(changed: false, process: ModeLaunchHost.process(app)) }
      }

      let app = try await HostOpen.launchApplication(
        bundleID: id, modifiers: command.modifiers, savedURL: URL(filePath: command.application.path),
      )
      return .init(changed: true, process: ModeLaunchHost.process(app, requireFinished: false))
    }
  }
}
