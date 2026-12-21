import Cocoa
import Foundation
import RuntimeEnvironment

public extension ApplicationSystem {
  final class RunningApplication: Sendable {
    public enum Mode: Sendable {
      case production(NSRunningApplication)
      #if DEBUG
        case testing(BundleIdentifier?)
      #endif
    }

    let mode: Mode

    public var bundleURL: URL? {
      switch mode {
      case let .production(application): application.bundleURL
      #if DEBUG
        case .testing: Testing.mock.bundleURL
      #endif
      }
    }

    public var bundleIdentifier: BundleIdentifier? {
      switch mode {
      case let .production(application):
        application.bundleIdentifier.map(BundleIdentifier.init)
      #if DEBUG
        case let .testing(bundleIdentifier): bundleIdentifier ?? Testing.mock.bundleIdentifier
      #endif
      }
    }

    public var isFinishedLaunching: Bool {
      switch mode {
      case let .production(application): application.isFinishedLaunching
      #if DEBUG
        case .testing: Testing.mock.isFinishedLaunching()
      #endif
      }
    }

    public var isHidden: Bool {
      switch mode {
      case let .production(application): application.isHidden
      #if DEBUG
        case .testing: Testing.mock.isHidden
      #endif
      }
    }

    public var isTerminated: Bool {
      switch mode {
      case let .production(application): application.isTerminated
      #if DEBUG
        case .testing: Testing.mock.onIsTerminated?(self) ?? Testing.mock.isTerminated
      #endif
      }
    }

    public init(_ mode: Mode) {
      self.mode = mode
    }

    public func isSameApplication(as other: RunningApplication) -> Bool {
      switch (mode, other.mode) {
      case let (.production(application), .production(otherApplication)):
        application == otherApplication
      #if DEBUG
        case (.testing, .testing): self === other
        default: false
      #endif
      }
    }

    @discardableResult
    public func activate(options: NSApplication.ActivationOptions = []) -> Bool {
      switch mode {
      case let .production(app):
        app.activate(options: options)
      #if DEBUG
        case .testing:
          Testing.mock.onActivate?(self, options) ?? Testing.mock.activate(options)
      #endif
      }
    }

    @discardableResult
    public func activate(
      from fromApplication: RunningApplication,
      options: NSApplication.ActivationOptions = [],
    ) -> Bool {
      switch (mode, fromApplication.mode) {
      case let (.production(app), .production(fromApp)):
        app.activate(from: fromApp, options: options)
      #if DEBUG
        case (.testing, .testing):
          Testing.mock.activateFrom(fromApplication, options)
        default: false
      #endif
      }
    }

    @discardableResult
    public func hide() -> Bool {
      switch mode {
      case let .production(application): application.hide()
      #if DEBUG
        case .testing: Testing.mock.onHide?(self) ?? Testing.mock.hide
      #endif
      }
    }

    @discardableResult
    public func terminate() -> Bool {
      switch mode {
      case let .production(application): application.terminate()
      #if DEBUG
        case .testing: Testing.mock.onTerminate?(self) ?? Testing.mock.terminate
      #endif
      }
    }

    @discardableResult
    public func unhide() -> Bool {
      switch mode {
      case let .production(application): application.unhide()
      #if DEBUG
        case .testing: Testing.mock.onUnhide?(self) ?? Testing.mock.unhide
      #endif
      }
    }

    public static func application(
      with bundleIdentifier: ApplicationSystem.BundleIdentifier,
      env: RuntimeEnvironment.Mode,
    ) -> RunningApplication? {
      runningApplications(with: bundleIdentifier, env: env).first
    }

    private static func runningApplications(
      with bundleIdentifier: ApplicationSystem.BundleIdentifier,
      env: RuntimeEnvironment.Mode,
    ) -> [RunningApplication] {
      switch env {
      case .production:
        Cocoa.NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier.value)
          .map { RunningApplication(.production($0)) }
      #if DEBUG
        case .testing:
          Testing.mock.runningApplicationsLookup?(bundleIdentifier)
            ?? Testing.mock.runningApplications.filter { $0.bundleIdentifier == bundleIdentifier }
      #endif
      }
    }
  }
}
