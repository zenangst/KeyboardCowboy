import Cocoa
import Foundation
import RuntimeEnvironment
import System

public enum FileSystem {}

public extension FileSystem {
  final class FileManager {
    private typealias Production = Foundation.FileManager

    private let env: RuntimeEnvironment.Mode

    public init(_ env: RuntimeEnvironment.Mode) {
      self.env = env
    }

    public func contents(atPath path: String) -> Data? {
      return switch env {
      case .production: Production.default.contents(atPath: path)
      #if DEBUG
        case .testing: Testing.mock.contentsAtPath
      #endif
      }
    }

    @discardableResult
    public func createFile(
      atPath path: String,
      contents data: Data?,
      attributes attr: [FileAttributeKey: Any]? = nil,
    ) -> Bool {
      switch env {
      case .production: Production.default.createFile(
          atPath: path,
          contents: data,
          attributes: attr,
        )
      #if DEBUG
        case .testing: Testing.mock.createFileAtPath?(path, data) ?? Testing.mock.createFile
      #endif
      }
    }

    public func createTemporaryDirectory() throws -> URL {
      switch env {
      case .production:
        let url = try URL(fileURLWithPath: String(decoding: createTemporaryDirectoryPath()))
        try Production.default.createDirectory(
          at: url,
          withIntermediateDirectories: true,
        )
        return url
      #if DEBUG
        case .testing:
          return try Testing.mock.createDirectoryAtUrl()
      #endif
      }
    }

    public func fileExists(atPath path: String) -> Bool {
      switch env {
      case .production: Production.default.fileExists(atPath: path)
      #if DEBUG
        case .testing: Testing.mock.fileExistsAtPath
      #endif
      }
    }

    public func removeItem(atPath path: String) throws {
      switch env {
      case .production: try Production.default.removeItem(atPath: path)
      #if DEBUG
        case .testing:
          if let removeItemAtPath = Testing.mock.removeItemAtPath {
            try removeItemAtPath(path)
          } else {
            try Testing.mock.removeItem?()
          }
      #endif
      }
    }

    // MARK: Private methods

    private func createTemporaryDirectoryPath() throws -> FilePath {
      var path = FilePath(Production.default.temporaryDirectory.path)

      if let bundleIdentifier = Bundle.main.bundleIdentifier {
        path.append(bundleIdentifier)
      }

      path.append(UUID().uuidString)

      return path
    }
  }
}
