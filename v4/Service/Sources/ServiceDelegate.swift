import AppKit
import Configuration
import OSLog

@MainActor
final class ServiceDelegate: NSObject, NSApplicationDelegate {
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "Configuration")
  private var watch: Task<Void, Never>?
  private(set) var configurationURL: URL?
  private(set) var configuration: ConfigurationDocument?
  private(set) var configurationError: String?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let arguments = Array(CommandLine.arguments.dropFirst())
    #if DEBUG || WINDOW_FOCUS_VALIDATION
    if runSmokeIfRequested(arguments) { return }
    #endif
    do {
      guard let url = try ConfigurationReader.overrideURL(in: arguments) else { return }
      configurationURL = url
      watch = Task { [weak self] in
        await ConfigurationReader.observe(from: url) { update in
          self?.apply(update)
        }
      }
    } catch {
      apply(.failure(error.localizedDescription))
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    watch?.cancel()
  }

  private func apply(_ update: ConfigurationReader.Update) {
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
    case let .failure(message):
      configurationError = message
      log.error("Configuration reload failed; previous snapshot unchanged: \(message, privacy: .private)")
    case .recovered:
      configurationError = nil
      log.notice("Configuration recovered with the same snapshot")
    }
  }
}
