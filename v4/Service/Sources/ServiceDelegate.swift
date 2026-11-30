import AppKit
import Configuration
import OSLog

@MainActor
final class ServiceDelegate: NSObject, NSApplicationDelegate {
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "Configuration")
  private var watch: Task<Void, Never>?
  private(set) var configurationOverrideURL: URL?
  private(set) var configuration: ConfigurationDocument?
  private(set) var configurationError: String?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let arguments = Array(CommandLine.arguments.dropFirst())
    #if DEBUG || WINDOW_FOCUS_VALIDATION
    if runSmokeIfRequested(arguments) { return }
    #endif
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
  }

  private func apply(_ update: ConfigurationReader.Update, usingDefault: Bool) {
    switch update {
    case let .snapshot(document):
      configuration = document
      configurationError = nil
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
    case .failure(.missingFile) where usingDefault && configuration == nil:
      configurationError = nil
    case let .failure(error):
      reportConfigurationError(error.localizedDescription)
    case .recovered:
      configurationError = nil
      log.notice("Configuration recovered with the same snapshot")
    }
  }

  private func reportConfigurationError(_ message: String) {
    configurationError = message
    log.error("Configuration reload failed; previous snapshot unchanged: \(message, privacy: .private)")
  }
}
