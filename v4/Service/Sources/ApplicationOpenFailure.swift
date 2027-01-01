import AppKit
import Commands
import HostOpen
import ServiceIPC

struct ApplicationOpenFailure: Sendable {
  let title: String
  let message: String

  @MainActor
  static func unavailable(_ command: Command.Application) -> Self? {
    unavailable(command, requiresRegisteredURL: true)
  }

  @MainActor
  static func unavailable(_ command: Command.Application, requiresRegisteredURL: Bool) -> Self? {
    let app = command.application
    guard command.action == .open, !app.bundleIdentifier.isEmpty else { return nil }

    let id = app.bundleIdentifier
    if app.path.isEmpty { return registration(command) }

    let url = URL(filePath: app.path).resolvingSymlinksInPath()
    guard app.path.hasPrefix("/"), app.path.hasSuffix(".app") else { return nil }
    guard FileManager.default.fileExists(atPath: url.path) else {
      return failure(command, "The application was not found at the configured path:\n\(app.path)")
    }

    let actualID = Bundle(url: url)?.bundleIdentifier
    guard actualID == id else {
      return failure(command, """
      The application at the configured path has a different bundle identifier.
      Configured: \(id)
      Found: \(actualID ?? "No bundle identifier")
      Path: \(app.path)
      """)
    }

    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
      !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path != url.path
    }) {
      return runningPath(command, actualPath: running.bundleURL?.path)
    }
    if requiresRegisteredURL {
      let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
      if registered?.resolvingSymlinksInPath().path != url.path {
        return registration(command, actualPath: registered?.path)
      }
    }
    return nil
  }

  static func runningPath(_ command: Command.Application, actualPath: String?) -> Self {
    failure(command, """
    The running application does not match the configured path.
    Configured: \(command.application.path)
    Running: \(actualPath ?? "Path unavailable")
    """)
  }

  static func registration(_ command: Command.Application, actualPath: String? = nil) -> Self {
    let app = command.application
    if app.path.isEmpty {
      return failure(command, "macOS could not verify a unique registered application for \(app.bundleIdentifier).")
    }
    let configured = "macOS could not verify the application registration for \(app.bundleIdentifier) at:\n\(app.path)"
    return failure(command, configured + (actualPath.map { "\nRegistered: \($0)" } ?? ""))
  }

  @MainActor
  static func launch(_ command: Command.Application, error: Error) -> Self? {
    guard command.action == .open, !(error is CancellationError), !(error is ServiceIPC.Failure),
          !(error is ServiceRunner.RunFailure) else { return nil }

    if case HostOpen.LiteralError.applicationNotFound = error {
      return unavailable(command, requiresRegisteredURL: false) ?? registration(command)
    }
    let systemError = error as NSError
    switch (systemError.domain, systemError.code) {
    case (NSCocoaErrorDomain, NSUserCancelledError),
         (NSCocoaErrorDomain, NSFileReadNoPermissionError),
         (NSPOSIXErrorDomain, Int(EACCES)),
         (NSPOSIXErrorDomain, Int(EPERM)),
         (NSPOSIXErrorDomain, Int(ECANCELED)),
         (NSOSStatusErrorDomain, Int(userCanceledErr)),
         (NSOSStatusErrorDomain, Int(kLSNoLaunchPermissionErr)):
      return nil
    default:
      return failure(command, "macOS could not launch or activate the application.\n\(error.localizedDescription)")
    }
  }

  static func activation(_ command: Command.Application) -> Self {
    failure(command, "The application opened, but macOS did not bring it to the foreground.")
  }

  private static func failure(_ command: Command.Application, _ message: String) -> Self {
    let app = command.application
    let name = app.displayName.isEmpty ? app.bundleIdentifier : app.displayName
    return Self(title: "Could Not Open \(name)", message: message)
  }
}
