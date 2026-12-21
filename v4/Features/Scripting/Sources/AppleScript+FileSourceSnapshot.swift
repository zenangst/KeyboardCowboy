import Darwin
import Foundation

public extension AppleScript {
  /// A bounded data-fork snapshot of plain UTF-8 AppleScript, before compilation or consent.
  struct FileSourceSnapshot: Sendable {
    public enum ReadError: Error, Equatable, Sendable {
      case invalidPath
      case unreadable(POSIXErrorCode)
      case notRegularFile
      case finderAlias
      case sourceTooLarge
      case unsupportedFormat
      case invalidSource
    }

    public static let maximumByteCount = 1_048_576

    public let path: String
    public let bytes: Data
    public let source: String

    /// Accepts an absolute path or `~/` relative to the current user's home.
    /// Does not interpolate, standardize path components, or follow links.
    public init(at path: String) throws {
      let path = try Self.literalAbsolutePath(path)
      let bytes = try Self.readBytes(atAbsolutePath: path)
      guard !bytes.starts(with: "FasdUAS".utf8) else { throw ReadError.unsupportedFormat }
      guard let decoded = String(data: bytes, encoding: .utf8),
            !bytes.contains(where: { ($0 < 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D) || $0 == 0x7F }),
            decoded.unicodeScalars.contains(where: { !$0.properties.isWhitespace && $0.value != 0xFEFF })
      else { throw ReadError.invalidSource }

      self.path = path
      self.bytes = bytes
      // Foundation consumes the leading BOM; the snapshot must reproduce the authorized bytes.
      source = bytes.starts(with: "\u{FEFF}".utf8) ? "\u{FEFF}" + decoded : decoded
    }

    /// After authorizing `bytes`, hand this snapshot's text to a compiler without reopening the path.
    @MainActor public func compile<Compiled>(using compiler: (String) throws -> Compiled) rethrows -> Compiled {
      try compiler(source)
    }

    static func literalAbsolutePath(_ path: String) throws -> String {
      guard !path.utf8.contains(0) else { throw ReadError.invalidPath }

      let expanded = path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
      guard expanded.hasPrefix("/") else { throw ReadError.invalidPath }

      return expanded
    }

    static func readBytes(atAbsolutePath path: String, rejectResourceFork: Bool = false) throws -> Data {
      let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
      guard descriptor >= 0 else { throw Self.readError }

      defer { close(descriptor) }

      var info = stat()
      guard fstat(descriptor, &info) == 0 else { throw Self.readError }
      guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw ReadError.notRegularFile }

      try Self.rejectFinderAlias(descriptor)
      if rejectResourceFork {
        let size = fgetxattr(descriptor, "com.apple.ResourceFork", nil, 0, 0, 0)
        if size >= 0 { throw ReadError.unsupportedFormat }
        guard errno == ENOATTR else { throw Self.readError }
      }

      return try readContents(descriptor)
    }

    private static func readContents(_ descriptor: Int32) throws -> Data {
      var bytes = Data()
      var buffer = [UInt8](repeating: 0, count: 16384)
      while bytes.count <= Self.maximumByteCount {
        let remaining = Self.maximumByteCount + 1 - bytes.count
        let count = read(descriptor, &buffer, min(remaining, buffer.count))
        if count == 0 { break }
        if count < 0 {
          if errno == EINTR { continue }
          throw Self.readError
        }
        bytes.append(contentsOf: buffer.prefix(count))
      }
      guard bytes.count <= Self.maximumByteCount else { throw ReadError.sourceTooLarge }

      return bytes
    }

    private static var readError: ReadError {
      .unreadable(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func rejectFinderAlias(_ descriptor: Int32) throws {
      var finderInfo = [UInt8](repeating: 0, count: 32)
      let count = fgetxattr(descriptor, "com.apple.FinderInfo", &finderInfo, finderInfo.count, 0, 0)
      if count < 0, errno == ENOATTR { return }
      guard count >= 0 else { throw Self.readError }
      guard count == finderInfo.count else { throw ReadError.unsupportedFormat }

      // Finder type 'alis' or the big-endian kIsAlias flag at offset 8.
      guard !finderInfo.starts(with: "alis".utf8), finderInfo[8] & 0x80 == 0 else { throw ReadError.finderAlias }
    }
  }
}
