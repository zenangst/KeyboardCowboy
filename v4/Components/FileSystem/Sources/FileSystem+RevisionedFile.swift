import Darwin
import Foundation
import os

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

    /// Replace one file only if its revision and every checked sidecar still match, including expected absence.
    /// With sidecar checks, use distinct local paths without symbolic links.
    public static func save(
      _ data: Data, replacing original: Data?, at url: URL, checking revisions: [URL: Data?],
    ) throws {
      guard !revisions.isEmpty else { return try save(data, replacing: original, at: url) }

      let checks = Array(revisions)
      let urls = [url] + checks.map(\.key)
      try validate(urls)

      let destination = NSFileAccessIntent.writingIntent(with: url, options: .forReplacing)
      let sidecars = checks.map { NSFileAccessIntent.readingIntent(with: $0.key, options: .withoutChanges) }
      let result = OSAllocatedUnfairLock(initialState: Result<Void, any Error>.failure(Failure.coordinationFailed))
      let completed = DispatchSemaphore(value: 0)
      let coordinator = NSFileCoordinator()
      // Submit the entire read/write set together; nesting requests can deadlock against update(at:checking:of:_:).
      coordinator.coordinate(with: [destination] + sidecars, queue: OperationQueue()) { error in
        let outcome = Result {
          if let error { throw error }

          let coordinatedURLs = [destination.url] + sidecars.map(\.url)
          guard coordinatedURLs.map(\.path) == urls.map(\.path) else { throw Failure.conflict }

          try validate(coordinatedURLs)
          for (sidecar, check) in zip(sidecars, checks) {
            guard try read(at: sidecar.url) == check.value else { throw Failure.conflict }
          }
          guard try read(at: destination.url) == original else { throw Failure.conflict }

          try write(data, replacing: original, at: destination.url)
        }
        result.withLock { $0 = outcome }
        completed.signal()
      }
      withExtendedLifetime(coordinator) { completed.wait() }
      try result.withLock { try $0.get() }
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
      guard let info = try status(at: url) else { return false }
      guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw Failure.readOnly }

      return true
    }

    private static func validate(_ urls: [URL]) throws {
      var paths = Set<String>()
      var inodes = [dev_t: Set<ino_t>]()
      for url in urls {
        let components = url.pathComponents
        guard url.isFileURL, url.host == nil || url.host == "localhost",
              components.first == "/", components.count > 1,
              !components.dropFirst().contains(where: { $0 == "." || $0 == ".." || $0.contains("\0") })
        else { throw Failure.conflict }

        // Check path aliases even when neither name exists yet.
        let path = url.standardizedFileURL.path.folding(options: .caseInsensitive, locale: nil)
        guard !paths.contains(where: { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") })
        else { throw Failure.conflict }

        paths.insert(path)
        var parent = url.deletingLastPathComponent()
        while parent.path != "/" {
          if let info = try status(at: parent), info.st_mode & mode_t(S_IFMT) != mode_t(S_IFDIR) {
            throw Failure.readOnly
          }
          parent.deleteLastPathComponent()
        }
        if let info = try status(at: url) {
          guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw Failure.readOnly }
          guard inodes[info.st_dev, default: []].insert(info.st_ino).inserted else { throw Failure.conflict }
        }
      }
    }

    private static func status(at url: URL) throws -> stat? {
      var info = stat()
      guard lstat(url.path, &info) == 0 else {
        if errno == ENOENT || errno == ENOTDIR { return nil }
        throw posixError(at: url)
      }

      return info
    }

    private static func posixError(at url: URL) -> NSError {
      NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
    }
  }
}
