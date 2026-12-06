import Darwin
import Foundation

public extension ServiceIPC {
  struct Endpoint: Sendable {
    public let directory: URL
    public var socket: URL { directory.appending(path: "kc.sock") }

    public init(directory: URL) {
      self.directory = directory.standardizedFileURL
    }

    public static func local() throws -> Self {
      if let override = ProcessInfo.processInfo.environment["KC_SOCKET_DIRECTORY"], !override.isEmpty {
        guard override.hasPrefix("/") else { throw Failure.accessDenied }

        return Self(directory: URL(fileURLWithPath: override, isDirectory: true))
      }
      // Resolve the same macOS per-user location even when the shell overrides TMPDIR.
      let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
      guard size > 1 else { throw Failure.transportError }

      var path = [CChar](repeating: 0, count: size)
      guard confstr(_CS_DARWIN_USER_TEMP_DIR, &path, size) == size else { throw Failure.transportError }

      let directory = URL(
        fileURLWithPath: String(
          decoding: path.dropLast().map(UInt8.init(bitPattern:)),
          as: UTF8.self,
        ),
        isDirectory: true)
      return Self(directory: directory.appending(path: "keyboardcowboy-v4", directoryHint: .isDirectory))
    }

    func validateDirectory(create: Bool) throws {
      if create, mkdir(directory.path, 0o700) != 0, errno != EEXIST { throw Failure.accessDenied }
      var info = stat()
      guard lstat(directory.path, &info) == 0 else {
        throw errno == ENOENT ? Failure.unavailable : Failure.accessDenied
      }
      guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == geteuid(),
            info.st_mode & 0o077 == 0 else { throw Failure.accessDenied }

      // Extended ACLs can grant access beyond the directory's POSIX mode.
      if let acl = acl_get_link_np(directory.path, ACL_TYPE_EXTENDED) {
        acl_free(UnsafeMutableRawPointer(acl))
        throw Failure.accessDenied
      }
      // Darwin returns ENOENT when the directory has no extended ACL.
      guard errno == ENOENT || errno == EOPNOTSUPP else { throw Failure.accessDenied }
    }

    func lockListener() throws -> Int32 {
      try validateDirectory(create: true)
      let lock = open(directory.appending(path: "listener.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
      guard lock >= 0 else { throw Failure.accessDenied }

      var info = stat()
      guard fstat(lock, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
        close(lock)
        throw Failure.accessDenied
      }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        close(lock)
        throw Failure.transportError
      }

      return lock
    }

    /// Call only while holding the listener lock.
    func removeStaleSocket() throws {
      var info = stat()
      guard lstat(socket.path, &info) == 0 else {
        if errno == ENOENT { return }
        throw Failure.accessDenied
      }
      guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK), info.st_uid == geteuid(),
            unlink(socket.path) == 0 else { throw Failure.accessDenied }
    }
  }
}
