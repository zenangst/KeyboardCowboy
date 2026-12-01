import AppKit

package extension HostOpen {
  enum LiteralError: Error { case applicationNotFound }

  /// Plain Launch Services opening. It doesn't search tabs or request Automation.
  @MainActor
  static func openLiteral(_ url: URL, in bundleID: String?, openEditor: () async throws -> Void) async throws -> Bool {
    try Task.checkCancellation()
    if isHost(bundleID) || (bundleID == nil && url.isFileURL
      && url.resolvingSymlinksInPath().standardizedFileURL == Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL) {
      try await openEditor()
      return true
    }

    let workspace = NSWorkspace.shared
    let configuration = NSWorkspace.OpenConfiguration()
    if let bundleID {
      guard let application = workspace.urlForApplication(withBundleIdentifier: bundleID)
      else { throw LiteralError.applicationNotFound }

      _ = try await workspace.open([url], withApplicationAt: application, configuration: configuration)
    } else {
      _ = try await workspace.open(url, configuration: configuration)
    }
    return true
  }

  @MainActor
  static func openApplication(_ bundleID: String, openEditor: () async throws -> Void) async throws -> Bool {
    try Task.checkCancellation()
    if isHost(bundleID) {
      try await openEditor()
      return true
    }
    let workspace = NSWorkspace.shared
    guard let application = workspace.urlForApplication(withBundleIdentifier: bundleID)
    else { throw LiteralError.applicationNotFound }

    _ = try await workspace.openApplication(at: application, configuration: .init())
    return true
  }

  private static func isHost(_ bundleID: String?) -> Bool {
    guard let bundleID, let host = Bundle.main.bundleIdentifier else { return false }

    return bundleID.caseInsensitiveCompare(host) == .orderedSame
  }
}
