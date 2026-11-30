import Darwin
import Dispatch
import Foundation

public extension FileSystem {
  /// Reports changes at one file URL. The immediate parent directory must exist
  /// when observation starts and remain in place for the lifetime of the watch.
  final class FileObserver: Sendable {
    public let changes: AsyncStream<Void>
    private let state: State

    public init(at url: URL) throws {
      let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      changes = stream
      state = State(url: url, continuation: continuation)
      try state.start()
    }

    deinit { cancel() }

    public func cancel() { state.cancel() }

    /// All mutable state is confined to the watch queue.
    private final class State: @unchecked Sendable {
      private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
          device = info.st_dev
          inode = info.st_ino
        }
      }

      private struct Revision: Equatable {
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int
        let size: off_t

        init(_ info: stat) {
          modifiedSeconds = info.st_mtimespec.tv_sec
          modifiedNanoseconds = info.st_mtimespec.tv_nsec
          changedSeconds = info.st_ctimespec.tv_sec
          changedNanoseconds = info.st_ctimespec.tv_nsec
          size = info.st_size
        }
      }

      private let url: URL
      private let continuation: AsyncStream<Void>.Continuation
      private let queue = DispatchQueue(label: "FileSystem.FileObserver")
      private var directorySource: (any DispatchSourceFileSystemObject)?
      private var fileSource: (any DispatchSourceFileSystemObject)?
      private var identity: Identity?

      init(url: URL, continuation: AsyncStream<Void>.Continuation) {
        self.url = url
        self.continuation = continuation
      }

      func start() throws {
        try queue.sync {
          let parent = url.deletingLastPathComponent()
          let descriptor = open(parent.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY)
          guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: parent.path])
          }

          let source = makeSource(descriptor, .write)
          let refresh: @Sendable () -> Void = { [weak self] in
            guard let self, self.refreshFile() else { return }

            self.continuation.yield()
          }
          source.setRegistrationHandler(handler: refresh)
          source.setEventHandler(handler: refresh)
          directorySource = source
          source.activate()
          _ = refreshFile()
        }
      }

      func cancel() {
        queue.sync {
          directorySource?.cancel()
          directorySource = nil
          fileSource?.cancel()
          fileSource = nil
          continuation.finish()
        }
      }

      /// Parent writes are only relevant if the watched path has changed identity.
      private func refreshFile() -> Bool {
        var info = stat()
        let current = stat(url.path, &info) == 0 ? Identity(info) : nil
        guard identity != current else { return false }

        fileSource?.cancel()
        fileSource = nil
        identity = nil
        guard current != nil else { return true }

        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return true }
        guard fstat(descriptor, &info) == 0 else {
          close(descriptor)
          return true
        }

        let opened = Identity(info)
        let baseline = Revision(info)
        let source = makeSource(descriptor, [.write, .extend, .attrib, .rename, .delete, .revoke])
        source.setRegistrationHandler { [weak self] in
          guard let self, self.identity == opened else { return }

          // Reconcile writes made after opening but before Dispatch registered the watch.
          var latest = stat()
          if self.refreshFile() || (fstat(descriptor, &latest) == 0 && Revision(latest) != baseline) {
            self.continuation.yield()
          }
        }
        source.setEventHandler { [weak self] in
          guard let self, self.identity == opened else { return }

          _ = self.refreshFile()
          self.continuation.yield()
        }
        identity = opened
        fileSource = source
        source.activate()
        return true
      }

      private func makeSource(
        _ descriptor: Int32, _ events: DispatchSource.FileSystemEvent,
      ) -> any DispatchSourceFileSystemObject {
        let source = DispatchSource.makeFileSystemObjectSource(
          fileDescriptor: descriptor,
          eventMask: events,
          queue: queue,
        )
        source.setCancelHandler { close(descriptor) }
        return source
      }
    }
  }
}
