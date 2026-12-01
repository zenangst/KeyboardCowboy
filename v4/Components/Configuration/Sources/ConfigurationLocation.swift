import Foundation

public struct ConfigurationLocation: Sendable {
  public let url: URL
  public let isDefault: Bool

  public static func resolve(
    in arguments: [String], homeDirectory: URL = .homeDirectory,
  ) throws -> Self {
    if let override = try ConfigurationReader.overrideURL(in: arguments) {
      return Self(url: override, isDefault: false)
    }
    return Self(
      url: homeDirectory
        .appending(path: ".config/keyboardcowboy/v4", directoryHint: .isDirectory)
        .appending(path: "workflows.json", directoryHint: .notDirectory),
      isDefault: true,
    )
  }

  /// The watcher needs an existing parent. Only prepare the app-owned directory.
  public func prepareForObservation() throws {
    guard isDefault else { return }

    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  }
}
