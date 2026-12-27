import AppKit
import Commands

package extension HostOpen {
  enum LiteralError: Error {
    case applicationNotFound, multipleAppInstances, applicationActionRejected, unsupportedApplicationAction
  }

  /// Plain Launch Services opening. It doesn't search tabs or request Automation.
  @MainActor
  static func openLiteral(_ url: URL, in bundleID: String?, openEditor: () async throws -> Void) async throws -> Bool {
    try Task.checkCancellation()
    if isHost(bundleID) || (bundleID == nil && isHostURL(url)) {
      try await openEditor()
      return true
    }

    let workspace = NSWorkspace.shared
    let configuration = NSWorkspace.OpenConfiguration()
    if let bundleID {
      guard let application = workspace.urlForApplication(withBundleIdentifier: bundleID)
      else { throw LiteralError.applicationNotFound }

      _ = try await workspace.open([url], withApplicationAt: application, configuration: configuration)
    } else {
      _ = try await workspace.open(url, configuration: configuration)
    }
    return true
  }

  @MainActor
  static func runApplication(
    _ action: Command.Application.Action, bundleID: String, modifiers: Set<Command.Application.Modifier>,
    savedURL: URL? = nil,
    openEditor: () async throws -> Void,
  ) async throws -> Bool {
    try Task.checkCancellation()
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    if action != .open {
      guard !isHost(bundleID), action != .peek else { throw LiteralError.unsupportedApplicationAction }

      return try await performRunningAction(action, applications: running)
    }
    if modifiers.contains(.onlyIfNotRunning), !running.isEmpty { return false }
    if isHost(bundleID) {
      try await openEditor()
      return true
    }
    _ = try await launchApplication(bundleID: bundleID, modifiers: modifiers, savedURL: savedURL)
    return true
  }

  @MainActor
  private static func performRunningAction(
    _ action: Command.Application.Action, applications: [NSRunningApplication],
  ) async throws -> Bool {
    guard applications.count <= 1 else { throw LiteralError.multipleAppInstances }
    guard let application = applications.first else { return false }

    let accepted: Bool
    switch action {
    case .close:
      accepted = application.terminate()
    case .hide, .unhide:
      return try await setHidden(action == .hide, application: application)
    case .open, .peek:
      throw LiteralError.unsupportedApplicationAction
    }
    guard accepted else { throw LiteralError.applicationActionRejected }

    return true
  }

  @MainActor
  private static func setHidden(_ hidden: Bool, application: NSRunningApplication) async throws -> Bool {
    guard application.isHidden != hidden else { return false }

    if hidden ? application.hide() : application.unhide() { return true }

    // AppKit can return false even when the visibility change takes effect.
    for _ in 0 ..< 10 {
      if application.isTerminated { break }
      if application.isHidden == hidden { return true }
      try await Task.sleep(for: .milliseconds(50))
    }
    guard !application.isTerminated, application.isHidden == hidden else {
      throw LiteralError.applicationActionRejected
    }

    return true
  }

  @MainActor
  static func launchApplication(
    bundleID: String, modifiers: Set<Command.Application.Modifier>, savedURL: URL? = nil,
  ) async throws -> NSRunningApplication {
    try Task.checkCancellation()
    let workspace = NSWorkspace.shared
    let application: URL
    if let savedURL {
      guard Bundle(url: savedURL)?.bundleIdentifier == bundleID else { throw LiteralError.applicationNotFound }

      application = savedURL
    } else {
      let registered = workspace.urlsForApplications(withBundleIdentifier: bundleID)
      guard registered.count == 1, let found = registered.first,
            found == workspace.urlForApplication(withBundleIdentifier: bundleID),
            Bundle(url: found)?.bundleIdentifier == bundleID
      else { throw LiteralError.applicationNotFound }

      application = found
    }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = !modifiers.contains(.background)
    configuration.hides = modifiers.contains(.hidden)
    let opened = try await workspace.openApplication(at: application, configuration: configuration)
    if modifiers.contains(.waitForAppToLaunch) {
      for _ in 0 ..< 20 {
        try Task.checkCancellation()
        if opened.isFinishedLaunching || opened.isTerminated { break }

        try await Task.sleep(for: .milliseconds(100))
      }
    }
    return opened
  }

  private static func isHostURL(_ url: URL) -> Bool {
    url.isFileURL && url.resolvingSymlinksInPath().standardizedFileURL ==
      Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
  }

  private static func isHost(_ bundleID: String?) -> Bool {
    guard let bundleID, let host = Bundle.main.bundleIdentifier else { return false }

    return bundleID.caseInsensitiveCompare(host) == .orderedSame
  }
}
