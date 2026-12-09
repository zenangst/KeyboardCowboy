import Darwin
import Foundation

public extension FileSystem {
  /// Byte-level revisions and coordinated, atomic saves for independent file formats.
  enum RevisionedFile {
    public enum Failure: LocalizedError {
      case conflict, readOnly, coordinationFailed

      public var errorDescription: String? {
        switch self {
        case .conflict: "The file changed on disk. Reload it before saving."
        case .readOnly: "Only a regular file can be edited; symbolic links are not supported."
        case .coordinationFailed: "The file could not be coordinated for saving."
        }
      }
    }

    public static func read(at url: URL) throws -> Data? {
      guard try exists(at: url) else { return nil }

      do {
        return try Data(contentsOf: url)
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
        return nil
      }
    }

    /// `nil` means the caller observed a missing file. Creating it must not overwrite a concurrent creation.
    public static func save(_ data: Data, replacing original: Data?, at url: URL) throws {
      guard try exists(at: url) == (original != nil) else { throw Failure.conflict }

      var coordinationError: NSError?
      var result: Result<Void, any Error>?
      NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
        result = Result {
          guard try read(at: url) == original else { throw Failure.conflict }

          try write(data, replacing: original, at: url)
        }
      }
      if let coordinationError { throw coordinationError }
      guard let result else { throw Failure.coordinationFailed }

      try result.get()
    }

    /// Read and update a sidecar while holding a coordinated read of its required source revision.
    public static func update(
      at url: URL, checking revision: Data, of sourceURL: URL,
      _ transform: (Data?) throws -> Data?,
    ) throws {
      guard try exists(at: sourceURL) else { throw Failure.conflict }

      _ = try exists(at: url)

      var coordinationError: NSError?
      var result: Result<Void, any Error>?
      NSFileCoordinator().coordinate(
        readingItemAt: sourceURL, options: [], writingItemAt: url, options: .forReplacing, error: &coordinationError,
      ) { sourceURL, url in
        result = Result {
          let original = try read(at: url)
          let updated = try transform(original)
          guard try read(at: sourceURL) == revision else { throw Failure.conflict }

          if let updated {
            try write(updated, replacing: original, at: url)
          }
        }
      }
      if let coordinationError { throw coordinationError }
      guard let result else { throw Failure.coordinationFailed }

      try result.get()
    }

    private static func write(_ data: Data, replacing original: Data?, at url: URL) throws {
      guard data != original else { return }

      if original != nil {
        try data.write(to: url, options: .atomic)
      } else {
        let staging = url.deletingLastPathComponent().appending(path: ".save-\(UUID().uuidString)")
        try data.write(to: staging, options: .withoutOverwriting)
        defer { try? Foundation.FileManager.default.removeItem(at: staging) }
        guard link(staging.path, url.path) == 0 else {
          if errno == EEXIST { throw Failure.conflict }
          throw posixError(at: url)
        }
      }
    }

    private static func exists(at url: URL) throws -> Bool {
      var info = stat()
      guard lstat(url.path, &info) == 0 else {
        if errno == ENOENT || errno == ENOTDIR { return false }
        throw posixError(at: url)
      }
      guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw Failure.readOnly }

      return true
    }

    private static func posixError(at url: URL) -> NSError {
      NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
    }
  }
}
