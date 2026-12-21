import Darwin
import Foundation

/// Arm before loading consent. A nonblocking kernel notification check closes the gap
/// between a filesystem change and delivery of the asynchronous reload notification.
final class ShellBindingRevision {
  private let queue = kqueue()
  private var descriptors: [Int32] = []
  private var invalidated = false

  init?(files: [URL]) {
    guard queue >= 0, let directory = files.first?.deletingLastPathComponent() else { return nil }

    for url in [directory] + files {
      let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
      guard fd >= 0 else { return nil }

      descriptors.append(fd)
      // Metadata-only events can outlive a byte-identical reload. Dispatch still verifies both files' bytes.
      let mask = NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE | (url == directory ? 0 : NOTE_WRITE | NOTE_EXTEND | NOTE_LINK)
      var change = kevent64_s(
        ident: UInt64(fd),
        filter: Int16(EVFILT_VNODE),
        flags: UInt16(EV_ADD),
        fflags: UInt32(mask),
        data: 0,
        udata: 0,
        ext: (0, 0),
      )
      var opened = stat(), current = stat()
      guard kevent64(queue, &change, 1, nil, 0, 0, nil) == 0,
            fstat(fd, &opened) == 0, lstat(url.path, &current) == 0,
            opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else { return nil }
    }
  }

  var isCurrent: Bool {
    guard !invalidated else { return false }

    var event = kevent64_s(), timeout = timespec()
    invalidated = kevent64(queue, nil, 0, &event, 1, 0, &timeout) != 0
    return !invalidated
  }

  deinit {
    for fd in descriptors { close(fd) }
    if queue >= 0 { close(queue) }
  }
}
