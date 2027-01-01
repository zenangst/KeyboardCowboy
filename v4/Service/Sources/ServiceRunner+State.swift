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
  typealias SearchCheck = @MainActor @Sendable (Bool) async throws -> Bool
  nonisolated static func searchAccessIsCurrent() -> Bool {
    AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled()
  }

  typealias TabPress = @MainActor @Sendable (String) async throws -> Bool
  static func hasSavedApplication(_ command: Command.Application, requiresRegisteredURL: Bool = true) -> Bool {
    let target = command.application
    let url = URL(filePath: target.path).resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: url.path), let bundle = Bundle(url: url),
          bundle.bundleIdentifier == target.bundleIdentifier,
          !requiresRegisteredURL ||
          NSWorkspace.shared
          .urlForApplication(withBundleIdentifier: target.bundleIdentifier)?
          .resolvingSymlinksInPath()
          .path == url.path
    else { return false }

    return NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier)
      .allSatisfy { $0.isTerminated || $0.bundleURL?.resolvingSymlinksInPath().path == url.path }
  }

  struct SavedRun: Sendable {
    let session: UUID
    let revision: Int
    var optedInRevision: SavedFileRevision?
    var activationIsCurrent: ApplicationActivation.TargetCheck?
    var shouldRecord = false
  }

  struct SavedFileRevision: Sendable {
    let url: URL
    let source: Data

    func validate() throws(ServiceIPC.Failure) {
      guard url.isFileURL, (try? ConfigurationReader.read(from: url)) == source else { throw .staleConfiguration }
    }
  }

  struct RunState: Sendable {
    struct Target: Sendable {
      let application: NSRunningApplication
      let launchDate: Date?

      init(application: NSRunningApplication) {
        self.application = application
        launchDate = application.launchDate
      }

      func matches(_ app: NSRunningApplication?) -> Bool {
        application == app && app?.launchDate == launchDate && !application.isTerminated
      }
    }

    var changed = false
    var invokedSystemAction = false
    var savedFile: ConfigurationFile?
    var validateRun: @MainActor @Sendable () throws -> Void = {}
    var optedInRevision: SavedFileRevision?
    var optedInSubmissionCheck: (@Sendable () throws -> Void)? {
      optedInRevision.map { revision in
        { @Sendable in try revision.validate() }
      }
    }

    var lastStepChanged = false
    var concurrentHandoff = false
    var keyboardTarget: Target?
    var activationIsCurrent: ApplicationActivation.TargetCheck?
    var handoffIsCurrent: (@MainActor @Sendable () -> Bool)?
    var reviewedAppProcess: GuardedApplicationLaunch.Process?
    var verifyTextFocus: (@MainActor @Sendable () async throws -> Void)?
    var searchFocus: AccessibilitySystem.Session.TextFocus?
    var checkSelectionSearch: SearchCheck?
    var pressTab: TabPress?
    var buttonWindow: WindowFocusTarget?
    var finalKeyLayout: KeyCodeSystem.Layout.ShortcutLookup?
    var textSearch: ServiceRunGate.Search?
    var matchedWindowID: CGWindowID?
    var originalFrontmostApplication: NSRunningApplication?
    var standaloneApplicationOpen = false
    var reportApplicationFailure: (@MainActor @Sendable (String, ApplicationOpenFailure) -> Void)?
    var keystrokeDelivery: HostInput.KeystrokeDelivery = .systemWide
    var contextVariables: [String: String] = [:]
    var shellContextTarget: Target?
    var shellResultApproval: ApprovedInlineShell?
    var commandOutput: String?
    var applyLegacyUserMode: (@MainActor @Sendable (
      LegacyUserModeState.Action, LegacyUserModeState.Key,
    ) throws -> (changed: Bool, isEnabled: Bool))?
  }

  enum RunFailure: Error {
    case keyboardTargetChanged, buttonUnavailable, movedWindowNotFocused, staleConfiguration, serviceStopped
  }

  struct OriginalRoutes {
    let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
    let routes: [String: ConfigurationFile.ImportedKeyboardRoute]
    let inactive: [String: (route: ConfigurationFile.ImportedKeyboardRoute, mode: String)]
  }

  struct RepeatHistory {
    private(set) var workflowID: String?

    mutating func scheduled(_ id: String, eligible: Bool) {
      if eligible { workflowID = id }
    }

    mutating func clear() {
      workflowID = nil
    }
  }
}
