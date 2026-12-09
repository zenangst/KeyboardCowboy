import AppKit

extension MenuBar {
  @MainActor
  struct Workspace {
    let frontmost: () -> Int32?
    let firstRunning: (String) -> Int32?
    let launch: @MainActor (URL) async throws -> Void
    let activate: (Int32) -> Bool

    static var live: Self {
      Self(
        frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        firstRunning: { identifier in
          NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { !$0.isTerminated })?
            .processIdentifier
        },
        launch: { url in
          let configuration = NSWorkspace.OpenConfiguration()
          configuration.activates = false
          _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        },
        activate: { NSRunningApplication(processIdentifier: $0)?.activate() ?? false },
      )
    }
  }

  struct ManualTarget: Equatable, Sendable {
    let processIdentifier: Int32
    let launchDate: Date?

    var isVerifiable: Bool {
      processIdentifier > 0 && processIdentifier != getpid() && launchDate != nil
    }

    func verify(frontmost: Self?) throws {
      guard frontmost == self else { throw ManualSelectionError.frontmostTargetChanged }
    }
  }
}

extension MenuBar.ManualTarget {
  init(_ application: NSRunningApplication) {
    self.init(processIdentifier: application.processIdentifier, launchDate: application.launchDate)
  }

  static func frontmost() -> Self? {
    guard let application = NSWorkspace.shared.frontmostApplication, !application.isTerminated else { return nil }

    return Self(application)
  }

  static func running(_ identifier: String) -> [Self] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
      .filter { !$0.isTerminated }
      .map(Self.init)
  }

  func activate() -> Bool {
    guard let application = NSRunningApplication(processIdentifier: processIdentifier),
          !application.isTerminated, Self(application) == self else { return false }

    return application.activate()
  }
}
