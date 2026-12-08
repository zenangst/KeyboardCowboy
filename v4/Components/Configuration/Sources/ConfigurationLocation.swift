import CryptoKit
import Foundation

public struct ConfigurationLocation: Sendable {
  public let url: URL
  public let isDefault: Bool

  /// Identifies this path and the exact bytes read from it without sending the configuration over IPC.
  public func snapshotDigest(for source: Data) -> Data {
    var digest = SHA256()
    digest.update(data: Data(url.standardizedFileURL.path.utf8))
    digest.update(data: Data([0]))
    digest.update(data: source)
    return Data(digest.finalize())
  }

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
