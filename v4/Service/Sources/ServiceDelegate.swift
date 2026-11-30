import AppKit
import Configuration
import os
import OSLog
import ServiceIPC

@MainActor
final class ServiceDelegate: NSObject, NSApplicationDelegate {
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "Configuration")
  private var watch: Task<Void, Never>?
  private var ipcServer: ServiceIPC.Server?
  private let ipcStatus = OSAllocatedUnfairLock(initialState: ServiceIPC.Status(
    serviceVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
    configuration: .loading, hasSnapshot: false,
  ))
  private(set) var configurationOverrideURL: URL?
  private(set) var configuration: ConfigurationDocument?
  private(set) var configurationError: String?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let arguments = Array(CommandLine.arguments.dropFirst())
    #if DEBUG || WINDOW_FOCUS_VALIDATION
    if runSmokeIfRequested(arguments) { return }
    #endif
    do {
      let status = ipcStatus
      ipcServer = try ServiceIPC.Server(at: .local()) { status.withLock { $0 } }
    } catch {
      log.error("Could not start kc status endpoint: \(error.localizedDescription, privacy: .public)")
    }
    do {
      let location = try ConfigurationLocation.resolve(in: arguments)
      try location.prepareForObservation()
      if !location.isDefault { configurationOverrideURL = location.url }
      watch = Task { [weak self] in
        await ConfigurationReader.observe(from: location.url) { update in
          self?.apply(update, usingDefault: location.isDefault)
        }
      }
    } catch {
      reportConfigurationError(error.localizedDescription)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    watch?.cancel()
    ipcServer?.stop()
  }

  private func apply(_ update: ConfigurationReader.Update, usingDefault: Bool) {
    switch update {
    case let .snapshot(document):
      configuration = document
      configurationError = nil
      publishStatus(.loaded)
      let groups = document.configurations.flatMap(\.groups)
      let workflows = groups.flatMap(\.workflows)
      let commands = workflows.flatMap(\.commands)
      let unsupported = commands.count { if case .unsupported = $0.content { true } else { false } }
      let invalid = commands.count { if case .invalid = $0.content { true } else { false } }
      log.notice("""
        Configuration snapshot loaded: \(document.configurations.count, privacy: .public) configurations, \
        \(groups.count, privacy: .public) groups, \(workflows.count, privacy: .public) workflows, \
        \(unsupported, privacy: .public) unsupported commands, \(invalid, privacy: .public) invalid commands
        """)
    case let .failure(.missingFile(url)) where configuration == nil:
      if usingDefault {
        configurationError = nil
        publishStatus(.missing)
      } else {
        reportConfigurationError(ConfigurationReader.ReadError.missingFile(url).localizedDescription, state: .missing)
      }
    case let .failure(error):
      reportConfigurationError(error.localizedDescription)
    case .recovered:
      configurationError = nil
      publishStatus(.loaded)
      log.notice("Configuration recovered with the same snapshot")
    }
  }

  private func reportConfigurationError(
    _ message: String, state: ServiceIPC.Status.Configuration = .reloadError,
  ) {
    configurationError = message
    publishStatus(state)
    log.error("Configuration reload failed; previous snapshot unchanged: \(message, privacy: .private)")
  }

  private func publishStatus(_ configurationState: ServiceIPC.Status.Configuration) {
    let hasSnapshot = configuration != nil
    ipcStatus.withLock {
      $0 = ServiceIPC.Status(
        serviceVersion: $0.serviceVersion, configuration: configurationState, hasSnapshot: hasSnapshot,
      )
    }
  }
}
