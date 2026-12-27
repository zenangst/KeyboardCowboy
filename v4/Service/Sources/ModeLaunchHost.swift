import AppKit
import Commands
import Configuration
import HostInput
import MachPortSystem
import ServiceIPC

@MainActor
struct ModeLaunchHost {
  typealias Launch = GuardedApplicationLaunch
  var registrations: (String) -> [Launch.Registration]
  var running: ([String]) -> [Launch.Process]?
  var tap: (ConfigurationFile.ImportedKeyboardRoute.Key, NSRunningApplication, HostInput.KeystrokeDelivery) throws
    -> Void
  var open: (URL, Bool, ContinuousClock.Instant) async throws -> Launch.Process?
  var openReviewedApplication: (Command.Application) async throws -> ServiceRunner.ReviewedAppOpenReceipt = { _ in
    throw ServiceIPC.Failure.unsupportedWorkflow
  }

  var applicationInventory: Launch.Inventory { .init(registrations: registrations, running: running) }

  func snapshotForSavedOpen(_ id: String) -> Launch.Inventory {
    let registered = registrations(id)
    let templateID = "com.apple.Safari.WebApp"
    let templates = Launch.requiresWebAppIdentity(id) ? registrations(templateID) : []
    return .init(registrations: {
      switch $0 {
      case id: registered
      case templateID: templates
      default: []
      }
    }, running: running)
  }

  static func process(_ app: NSRunningApplication, requireFinished: Bool = true) -> Launch.Process? {
    guard !app.isTerminated, !requireFinished || app.isFinishedLaunching,
          let date = app.launchDate, let id = app.bundleIdentifier,
          let wrapper = app.bundleURL, let executable = app.executableURL else { return nil }

    return .init(pid: app.processIdentifier, launched: date, identifier: id, wrapper: wrapper, executable: executable)
  }

  static func native() -> Self {
    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: nil,
      syntheticSignature: KeyboardActivation.syntheticSignature,
    )
    return .init(registrations: { id in
      NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(Launch.Registration.init(url:))
    }, running: { ids in
      var result: [Launch.Process] = []
      for id in Set(ids) {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where !app.isTerminated {
          guard let snapshot = process(app) else { return nil }

          result.append(snapshot)
        }
      }
      return result
    }, tap: { key, app, delivery in
      try HostInput.postKeyboardPair(
        key.code,
        CGEventFlags(rawValue: key.flags),
        delivery: delivery,
        to: app,
        using: poster,
      )
    }, open: { url, activates, deadline in
      let options = NSWorkspace.OpenConfiguration()
      options.activates = activates
      options.promptsUserIfNeeded = false
      // Bound the wait even if Launch Services never calls back. Never retry an issued open.
      let (stream, completion) = AsyncStream<NSRunningApplication>.makeStream()
      let timeout = Task {
        try await Task.sleep(until: deadline, clock: .continuous)
        completion.finish()
      }
      defer { timeout.cancel() }
      NSWorkspace.shared.openApplication(at: url, configuration: options) { app, error in
        if error == nil, let app { completion.yield(app) }
        completion.finish()
      }
      for await app in stream {
        while !app.isTerminated, !app.isFinishedLaunching, ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(25))
        }
        guard ContinuousClock.now < deadline else { return nil }

        return process(app)
      }
      return nil
    }, openReviewedApplication: ServiceRunner.Native.openReviewedApplication)
  }
}
