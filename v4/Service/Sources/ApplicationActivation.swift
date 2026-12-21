import AppKit
import ApplicationTriggers
import Configuration
import OSLog

@MainActor
final class ApplicationActivation {
  typealias TargetCheck = @MainActor @Sendable () -> Bool
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ApplicationActivation")
  private var installation: ApplicationTriggers.Installation?
  private var pending: Task<Void, Never>?
  private let source: ApplicationTriggers.Source
  private let frontmost: @MainActor @Sendable () -> NSRunningApplication?
  private let running: @MainActor @Sendable (String) -> [NSRunningApplication]

  init(
    source: ApplicationTriggers.Source = .workspace(),
    frontmost: @escaping @MainActor @Sendable ()
      -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
    running: @escaping @MainActor @Sendable (String)
      -> [NSRunningApplication] = { NSRunningApplication.runningApplications(withBundleIdentifier: $0) },
  ) {
    self.source = source
    self.frontmost = frontmost
    self.running = running
  }

  func replace(
    from document: ConfigurationDocument?,
    run: @escaping @MainActor (ApplicationTriggers.Match, @escaping TargetCheck) async -> Void,
  ) {
    stop()
    guard let rule = Self.rule(in: document) else { return }

    installation = ApplicationTriggers.install(rules: [rule], source: source) { [weak self] matches in
      guard let self, pending == nil, let match = matches.first else { return }

      let bundle = match.bundleIdentifier
      let lookup: @MainActor @Sendable () -> NSRunningApplication? = if match.context == .launched {
        { [running] in
          let matches = running(bundle).filter { !$0.isTerminated }
          return matches.count == 1 ? matches.first : nil
        }
      } else {
        frontmost
      }
      guard let target = lookup(), !target.isTerminated, target.bundleIdentifier == bundle else { return }

      if match.context == .launched, match.launchIdentity?.matches(target) != true { return }

      let isCurrent: TargetCheck = { [pid = target.processIdentifier, launch = target.launchDate] in
        guard let current = lookup(), !target.isTerminated, !current.isTerminated else { return false }

        return current == target && current.bundleIdentifier == bundle &&
          current.processIdentifier == pid && current.launchDate == launch
      }

      pending = Task { [weak self] in
        defer { if !Task.isCancelled { self?.pending = nil } }
        guard !Task.isCancelled, isCurrent() else { return }

        await run(match, isCurrent)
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

    return .init(
      workflowID: route.workflowID,
      bundleIdentifier: route.bundleIdentifier,
      contexts: Set(route.contexts.compactMap(ApplicationTriggers.Context.init(rawValue:))),
    )
  }
}
