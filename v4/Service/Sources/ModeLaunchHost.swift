import AppKit
import Commands
import Configuration
import Darwin
import HostInput
import MachPortSystem
import ServiceIPC

@MainActor
struct ModeLaunchHost {
  typealias Launch = GuardedApplicationLaunch
  var registrations: (String) -> [Launch.Registration]
  var running: ([String]) -> [Launch.Process]? {
    // Replacing the provider also replaces the evidence for saved Open.
    didSet { savedOpenRunning = nil }
  }

  var tap: (ConfigurationFile.ImportedKeyboardRoute.Key, NSRunningApplication, HostInput.KeystrokeDelivery) throws
    -> Void
  var open: (URL, Bool, ContinuousClock.Instant) async throws -> Launch.Process?
  var openReviewedApplication: (Command.Application) async throws -> ServiceRunner.ReviewedAppOpenReceipt = { _ in
    throw ServiceIPC.Failure.unsupportedWorkflow
  }

  var savedOpenRunning: (([String]) -> [Launch.Process]?)?
  var runningForSavedOpen: ([String]) -> [Launch.Process]? { savedOpenRunning ?? running }
  var savedOpenInventory: Launch.Inventory { .init(registrations: registrations, running: runningForSavedOpen) }

  func matchesSavedOpenFocus(
    _ app: NSRunningApplication, expected: Launch.Process,
    command: Command.Application, pin: Launch.Inventory.PathlessOpen?,
  ) -> Bool {
    Self.process(app, forSavedOpen: true) == expected &&
      savedOpenInventory.matchesSavedApplication(command, pin: pin, candidate: expected)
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

  static func process(
    _ app: NSRunningApplication, requireFinished: Bool = true, forSavedOpen: Bool = false,
  ) -> Launch.Process? {
    guard !app.isTerminated, !requireFinished || app.isFinishedLaunching,
          let id = app.bundleIdentifier, let wrapper = app.bundleURL, let executable = app.executableURL,
          let date = app.launchDate ?? (forSavedOpen ? kernelStartTime(app) : nil) else { return nil }

    return .init(pid: app.processIdentifier, launched: date, identifier: id, wrapper: wrapper, executable: executable)
  }

  private static func kernelStartTime(_ app: NSRunningApplication) -> Date? {
    let pid = app.processIdentifier
    // Bind the kernel timestamp to the same live AppKit process on both sides of the PID lookup.
    guard pid > 0, let before = NSRunningApplication(processIdentifier: pid),
          before == app, !before.isTerminated else { return nil }

    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
          info.pbi_pid == pid, info.pbi_start_tvsec > 0, info.pbi_start_tvusec < 1_000_000,
          let after = NSRunningApplication(processIdentifier: pid), after == before,
          !after.isTerminated, !before.isTerminated, !app.isTerminated else { return nil }

    return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
  }

  private static func runningProcesses(_ ids: [String], forSavedOpen: Bool) -> [Launch.Process]? {
    var result: [Launch.Process] = []
    for id in Set(ids) {
      for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where !app.isTerminated {
        guard let snapshot = process(app, forSavedOpen: forSavedOpen) else { return nil }

        result.append(snapshot)
      }
    }
    return result
  }

  static func native() -> Self {
    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: nil,
      syntheticSignature: KeyboardActivation.syntheticSignature,
    )
    return .init(registrations: { id in
      NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(Launch.Registration.init(url:))
    }, running: { ids in
      runningProcesses(ids, forSavedOpen: false)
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
    }, openReviewedApplication: ServiceRunner.Native.openReviewedApplication, savedOpenRunning: {
      runningProcesses($0, forSavedOpen: true)
    })
  }
}
