import Darwin
import Dispatch
import Foundation

extension ServiceIPC {
  enum Socket {
    static let defaultFrameLimit = 8192

    static func open() throws -> Int32 {
      let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard descriptor >= 0 else { throw Failure.transportError }

      do {
        try configure(descriptor)
        return descriptor
      } catch {
        close(descriptor)
        throw error
      }
    }

    static func configure(_ descriptor: Int32) throws {
      var enabled: Int32 = 1
      guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
      else { throw Failure.transportError }
    }

    static func verifyPeer(_ descriptor: Int32) throws {
      var user: uid_t = 0
      var group: gid_t = 0
      guard getpeereid(descriptor, &user, &group) == 0, user == geteuid() else {
        throw Failure.accessDenied
      }
    }

    static func withAddress<Result>(
      _ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result,
    ) throws -> Result {
      var address = sockaddr_un()
      let path = url.path.utf8CString
      guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.transportError }

      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &address.sun_path) { destination in
        path.withUnsafeBytes { source in destination.copyBytes(from: source) }
      }
      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
    }

    static func connect(_ descriptor: Int32, to url: URL, deadline: DispatchTime) throws {
      let result = try withAddress(url) { Darwin.connect(descriptor, $0, $1) }
      if result == 0 { return }
      var code = errno
      if code == EINPROGRESS {
        try wait(descriptor, for: Int16(POLLOUT), deadline: deadline)
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &code, &length) == 0 else { throw Failure.transportError }
      }
      switch code {
      case 0: return
      case ENOENT, ECONNREFUSED: throw Failure.unavailable
      case EACCES, EPERM: throw Failure.accessDenied
      default: throw Failure.transportError
      }
    }

    static func receive(_ descriptor: Int32, deadline: DispatchTime, limit: Int = defaultFrameLimit) throws -> Data {
      var frame = Data()
      var buffer = [UInt8](repeating: 0, count: 1024)
      while frame.count <= limit {
        try wait(descriptor, for: Int16(POLLIN), deadline: deadline)
        let count = buffer.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
        if count < 0, errno == EINTR || errno == EAGAIN { continue }
        guard count > 0 else { throw Failure.transportError }

        if let newline = buffer.prefix(count).firstIndex(of: 0x0A) {
          guard frame.count + newline <= limit else { throw Failure.transportError }

          frame.append(contentsOf: buffer.prefix(newline))
          return frame
        }
        frame.append(contentsOf: buffer.prefix(count))
      }
      throw Failure.transportError
    }

    static func send(
      _ value: some Encodable, to descriptor: Int32, deadline: DispatchTime, limit: Int = defaultFrameLimit,
    ) throws {
      try sendFrame(encodeFrame(value, limit: limit), to: descriptor, deadline: deadline)
    }

    static func encodeFrame(_ value: some Encodable, limit: Int = defaultFrameLimit) throws -> Data {
      var frame = try JSONEncoder().encode(value)
      guard frame.count <= limit else { throw Failure.responseTooLarge }

      frame.append(0x0A)
      return frame
    }

    static func sendFrame(_ frame: Data, to descriptor: Int32, deadline: DispatchTime) throws {
      try frame.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { throw Failure.transportError }

        var sent = 0
        while sent < bytes.count {
          try wait(descriptor, for: Int16(POLLOUT), deadline: deadline)
          let count = Darwin.send(descriptor, base.advanced(by: sent), bytes.count - sent, 0)
          if count < 0, errno == EINTR || errno == EAGAIN { continue }
          guard count > 0 else { throw Failure.transportError }

          sent += count
        }
      }
    }

    private static func wait(_ descriptor: Int32, for events: Int16, deadline: DispatchTime) throws {
      var state = pollfd(fd: descriptor, events: events, revents: 0)
      while true {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline.uptimeNanoseconds else { throw Failure.timedOut }

        let remaining = deadline.uptimeNanoseconds - now
        let result = poll(&state, 1, Int32(remaining / 1_000_000 + 1))
        if result > 0 { return }
        if result < 0, errno == EINTR { continue }
        throw result == 0 ? Failure.timedOut : Failure.transportError
      }
    }
  }
}
