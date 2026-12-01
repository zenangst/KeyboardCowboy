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
    guard let file = document?.file, !file.requiresActivationReview else { return nil }
    let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
    let candidates = file.configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.compactMap { workflow -> ApplicationTriggers.Rule? in
          guard configuration.userModes == nil, group.rule == nil, group.userModes == nil, group.isEnabled,
                workflow.isEnabled, !workflow.id.isEmpty, let bundleID = workflow.applicationActivationBundleID,
                isExactBundleID(bundleID), bundleID != Bundle.main.bundleIdentifier else { return nil }
          return .init(workflowID: workflow.id, bundleIdentifier: bundleID, contexts: [.frontMost])
        }
      }
    }
    guard candidates.count == 1, let rule = candidates.first,
          workflows.filter({ $0.id == rule.workflowID }).count == 1 else { return nil }
    return rule
  }

  private static func isExactBundleID(_ id: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
    return id.contains(".") && id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
      !part.isEmpty && part.unicodeScalars.allSatisfy(allowed.contains)
    }
  }
}
