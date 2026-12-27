import Darwin
import Foundation

extension ProcessSystem.Process {
  /// Drains both output pipes while the direct child runs. Descendants that keep
  /// the pipes open are allowed a short grace period after the child exits.
  /// Captures at most 64 MiB per stream, throwing the corresponding
  /// `CaptureError` rather than truncating when either limit is exceeded.
  /// Stderr overflow is reported even when stdout would otherwise be preferred.
  /// On capture failure, the direct child is terminated and reaped.
  public func runAndCaptureOutput(requireCompleteOutput: Bool = false) throws -> (stdout: Data?, stderr: Data?) {
    try Task.checkCancellation()
    do {
      return try captureOutput(requireCompleteOutput: requireCompleteOutput)
    } catch {
      try Task.checkCancellation()
      throw error
    }
  }

  private func captureOutput(requireCompleteOutput: Bool) throws -> (stdout: Data?, stderr: Data?) {
    #if DEBUG
    if case .testing = mode { return try captureTestOutput() }
    #endif
    guard case let .production(child) = mode,
          let output = standardOutput?.readingDescriptor,
          let error = standardError?.readingDescriptor
    else {
      throw CocoaError(.fileReadUnknown)
    }

    let spool = try Self.makeSpool()
    defer { close(spool) }

    for fd in [output, error] {
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }

    try Task.checkCancellation()
    try child.run()
    defer {
      standardOutput?.closeReading()
      standardError?.closeReading()
    }
    var finished = false
    defer {
      if !finished {
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
      }
    }
    var capture = BoundedCapture(descriptors: [output, error], spool: spool)
    try capture.drain(child)
    if requireCompleteOutput, capture.open.contains(true) { throw CaptureError.outputNotClosed }
    child.waitUntilExit()
    finished = true
    try Task.checkCancellation()
    let stdout = capture.stdout
    if child.terminationReason == .exit, child.terminationStatus == 0,
       String(data: stdout, encoding: .utf8) != nil { return (stdout, nil) }
    return try (stdout, capture.readErrorOutput())
  }

  #if DEBUG
  private func captureTestOutput() throws -> (stdout: Data?, stderr: Data?) {
    try Task.checkCancellation()
    try run()
    let stdout: Data? = if let read = Testing.mock.readStandardOutput {
      try read()
    } else {
      try standardOutput?.fileHandleForReading.readToEnd()
    }
    let stderr: Data? = if let read = Testing.mock.readStandardError {
      try read()
    } else {
      try standardError?.fileHandleForReading.readToEnd()
    }
    waitUntilExit()
    try Task.checkCancellation()
    return (stdout, stderr)
  }
  #endif

  private static func makeSpool() throws -> Int32 {
    // Atomic O_CLOEXEC avoids the mkstemp/fcntl race with concurrent launches.
    // O_EXCL rejects existing files and symlinks; the file is private and
    // unlinked immediately after creation.
    var spool: Int32 = -1
    var spoolPath = ""
    for _ in 0 ..< 16 {
      spoolPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("cowboy-stderr-\(UUID().uuidString)")
      spool = open(spoolPath, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
      if spool >= 0 { break }
      if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    guard spool >= 0 else { throw POSIXError(.EEXIST) }
    guard unlink(spoolPath) == 0 else {
      let code = errno
      close(spool)
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    return spool
  }

  private struct BoundedCapture {
    let descriptors: [Int32]
    let spool: Int32
    var stdout = Data()
    var stderrSize = 0
    var open = [true, true]
    var exitedAt: UInt64?
    var pendingAtExit = [Int32](repeating: 0, count: 2)
    var buffer = [UInt8](repeating: 0, count: 65536)

    mutating func drain(_ child: Foundation.Process) throws {
      while open.contains(true) || child.isRunning {
        try Task.checkCancellation()
        let now = DispatchTime.now().uptimeNanoseconds
        if !child.isRunning, exitedAt == nil { try recordExit(at: now) }
        if let exitedAt, now - exitedAt >= 500_000_000, pendingAtExit.allSatisfy({ $0 <= 0 }) { break }
        var pollDescriptors = descriptors.enumerated().map {
          pollfd(fd: open[$0.offset] ? $0.element : -1, events: Int16(POLLIN), revents: 0)
        }
        let result = poll(&pollDescriptors, nfds_t(pollDescriptors.count), 25)
        if result < 0 {
          if errno == EINTR { continue }
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        for index in 0 ..< 2 where open[index] && pollDescriptors[index].revents != 0 {
          try readPipe(index, events: pollDescriptors[index].revents)
        }
      }
    }

    mutating func recordExit(at now: UInt64) throws {
      exitedAt = now
      // Preserve bytes already buffered when the direct child exits, even
      // if a slow spool write consumes the descendant grace period.
      for index in 0 ..< 2 where open[index] {
        // Darwin's FIONREAD (_IOR('f', 127, int)) is not imported by Swift.
        guard ioctl(descriptors[index], 0x4004_667F, &pendingAtExit[index]) == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
      }
    }

    mutating func readPipe(_ index: Int, events: Int16) throws {
      if events & Int16(POLLNVAL) != 0 {
        throw POSIXError(.EBADF)
      }
      let count = read(descriptors[index], &buffer, buffer.count)
      if count == 0 { open[index] = false; pendingAtExit[index] = 0; return }
      if count < 0 {
        if errno == EINTR || errno == EAGAIN { return }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      pendingAtExit[index] = max(0, pendingAtExit[index] - Int32(count))
      if index == 0 {
        guard count <= ProcessSystem.Process.standardOutputCaptureLimit - stdout.count else {
          throw CaptureError.standardOutputLimitExceeded(limit: ProcessSystem.Process.standardOutputCaptureLimit)
        }

        stdout.append(contentsOf: buffer.prefix(count))
      } else {
        guard count <= ProcessSystem.Process.standardErrorCaptureLimit - stderrSize else {
          throw CaptureError.standardErrorLimitExceeded(limit: ProcessSystem.Process.standardErrorCaptureLimit)
        }

        try appendError(count)
      }
    }

    mutating func appendError(_ count: Int) throws {
      stderrSize += count
      var written = 0
      while written < count {
        let n = buffer.withUnsafeBytes { write(spool, $0.baseAddress!.advanced(by: written), count - written) }
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        written += n
      }
    }

    mutating func readErrorOutput() throws -> Data {
      guard lseek(spool, 0, SEEK_SET) >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

      var stderr = Data()
      while true {
        try Task.checkCancellation()
        let count = read(spool, &buffer, buffer.count)
        if count == 0 { break }
        if count < 0 {
          if errno == EINTR { continue }
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        stderr.append(contentsOf: buffer.prefix(count))
      }
      return stderr
    }
  }
}
