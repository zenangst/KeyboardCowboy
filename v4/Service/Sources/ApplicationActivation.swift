import AppKit
import ApplicationTriggers
import Configuration
import OSLog

@MainActor
final class ApplicationActivation {
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ApplicationActivation")
  private var installation: ApplicationTriggers.Installation?
  private var pending: Task<Void, Never>?

  func replace(
    from document: ConfigurationDocument?,
    run: @escaping @MainActor (ApplicationTriggers.Match) async -> Void,
  ) {
    stop()
    guard let rule = Self.rule(in: document) else { return }

    installation = ApplicationTriggers.install(rules: [rule]) { [weak self] matches in
      guard let self, pending == nil, let match = matches.first else { return }

      pending = Task { [weak self] in
        defer { if !Task.isCancelled { self?.pending = nil } }
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == match.bundleIdentifier
        else { return }

        await run(match)
      }
    }
    log.info("Application activation trigger installed.")
  }

  func stop() {
    installation?.stop()
    installation = nil
    pending?.cancel()
    pending = nil
  }

  static func rule(in document: ConfigurationDocument?) -> ApplicationTriggers.Rule? {
    guard let file = document?.file, !file.requiresActivationReview,
          let route = file.applicationActivation(
            excluding: Bundle.main.bundleIdentifier ?? ConfigurationFile.serviceBundleIdentifier,
          ) else { return nil }

    return .init(workflowID: route.workflowID, bundleIdentifier: route.bundleIdentifier, contexts: [.frontMost])
  }
}
