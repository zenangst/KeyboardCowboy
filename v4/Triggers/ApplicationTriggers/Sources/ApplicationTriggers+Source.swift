import AppKit
import Combine

public extension ApplicationTriggers {
  struct Snapshot: Sendable {
    public var runningBundleIdentifiers: [String]
    public var frontmostBundleIdentifier: String?

    public init(runningBundleIdentifiers: [String], frontmostBundleIdentifier: String?) {
      self.runningBundleIdentifiers = runningBundleIdentifiers
      self.frontmostBundleIdentifier = frontmostBundleIdentifier
    }
  }

  struct LaunchIdentity: Equatable, Sendable {
    private let application: NSRunningApplication
    private let pid: pid_t
    private let launchDate: Date?

    fileprivate init(_ application: NSRunningApplication) {
      self.application = application
      pid = application.processIdentifier
      launchDate = application.launchDate
    }

    public func matches(_ current: NSRunningApplication) -> Bool {
      pid > 0 && !application.isTerminated && !current.isTerminated &&
        current == application && current.processIdentifier == pid && current.launchDate == launchDate
    }
  }

  enum Change: Sendable {
    case runningApplications([String], observed: [String: LaunchIdentity] = [:])
    case frontmostApplication(String?)

    /// Pin unique processes before the asynchronous hop to the main queue.
    public static func observedRunningApplications(_ applications: [NSRunningApplication]) -> Self {
      var identifiers: [String] = []
      var unique: [String: LaunchIdentity] = [:]
      var seen: Set<String> = []
      for application in applications {
        guard let bundle = application.bundleIdentifier else { continue }

        identifiers.append(bundle)
        unique[bundle] = seen.insert(bundle).inserted ? LaunchIdentity(application) : nil
      }
      return .runningApplications(identifiers, observed: unique)
    }
  }

  @MainActor
  struct Source {
    let snapshot: @MainActor () -> Snapshot
    let observe: @MainActor (@escaping @MainActor (Change) -> Void) -> AnyCancellable

    public init(
      snapshot: @escaping @MainActor () -> Snapshot,
      observe: @escaping @MainActor (@escaping @MainActor (Change) -> Void) -> AnyCancellable,
    ) {
      self.snapshot = snapshot
      self.observe = observe
    }

    public static func workspace(_ workspace: NSWorkspace = .shared) -> Self {
      Self(snapshot: {
        Snapshot(runningBundleIdentifiers: workspace.runningApplications.compactMap(\.bundleIdentifier),
                 frontmostBundleIdentifier: workspace.frontmostApplication?.bundleIdentifier)
      }, observe: { handler in
        workspace.publisher(for: \.runningApplications, options: [.new])
          .map { Change.observedRunningApplications($0) }
          .merge(with: workspace.publisher(for: \.frontmostApplication, options: [.new])
            .map { Change.frontmostApplication($0?.bundleIdentifier) })
          .receive(on: DispatchQueue.main)
          .sink { @Sendable change in
            MainActor.assumeIsolated { handler(change) }
          }
      })
    }
  }
}
