import AppKit

@MainActor
enum TabHoldActions {
  private static let spotlight = "com.apple.Spotlight"
  private static let rex = "com.superlogical.rex"

  static func preflight() throws {
    _ = try applicationURL(for: spotlight)
    _ = try applicationURL(for: rex)
  }

  /// Launch Services can open Spotlight.app but does not confirm that its search field appeared.
  static func openSpotlight() async throws {
    try await open(spotlight)
  }

  static func openRex() async throws {
    try await open(rex)
  }

  private static func open(_ identifier: String) async throws {
    let url = try applicationURL(for: identifier)
    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
  }

  private static func applicationURL(for identifier: String) throws -> URL {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
          Bundle(url: url)?.bundleIdentifier == identifier
    else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kLSApplicationNotFoundErr),
                    userInfo: [NSLocalizedDescriptionKey: "Application unavailable: \(identifier)"])
    }

    return url
  }
}
