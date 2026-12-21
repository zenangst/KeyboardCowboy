import ApplicationSystem
import RuntimeEnvironment
import UserSpace

extension Operation {
  final class Unhide: Sendable {
    private let env: RuntimeEnvironment.Mode
    private let workspace: Application.Workspace

    init(_ env: RuntimeEnvironment.Mode) {
      self.env = env
      workspace = Application.Workspace(env)
    }

    @discardableResult
    func callAsFunction(
      _ bundleIdentifier: ApplicationSystem.BundleIdentifier,
      snapshot _: UserSpace.Snapshot,
    ) async -> Bool {
      guard !Task.isCancelled, workspace.frontmostApplication?.bundleIdentifier != bundleIdentifier,
            let application = ApplicationSystem.RunningApplication.application(
              with: bundleIdentifier,
              env: env,
            ), !Task.isCancelled else { return false }

      return application.unhide()
    }
  }
}
