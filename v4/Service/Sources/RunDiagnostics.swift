import CryptoKit
import Foundation
import OSLog
import ServiceIPC

/// Only the serial writer touches file state. Never pass command arguments, names, output or error descriptions.
final class RunDiagnostics: @unchecked Sendable {
  @MainActor static var active: RunDiagnostics?
  @TaskLocal static var runID: UUID?
  private let queue = DispatchQueue(label: "com.zenangst.keyboardcowboy.v4.diagnostics", qos: .utility)
  private let directory: URL
  private let limit: Int
  private var currentDay: Int?
  private var file: FileHandle?
  private var size = 0

  init(directory: URL, limit: Int = 2 * 1024 * 1024) {
    self.directory = directory
    self.limit = limit
  }

  @MainActor static func trace(
    _ source: String, workflow: String? = nil,
    operation: () async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    guard let active else { return try await operation() }

    let result: Result<ServiceIPC.CommandResult, ServiceIPC.Failure> = await $runID.withValue(UUID()) {
      let start = DispatchTime.now()
      active.record("start source=\(source)", workflow: workflow)
      do throws(ServiceIPC.Failure) {
        let result = try await operation()
        active.record("finish outcome=\(result.outcome.rawValue)", since: start)
        return .success(result)
      } catch {
        active.record("finish error=\(error.rawValue)", since: start)
        return .failure(error)
      }
    }
    return try result.get()
  }

  func record(
    _ event: String,
    workflow: String? = nil,
    step: String? = nil,
    since start: DispatchTime? = nil,
    at date: Date = Date(),
  ) {
    let run = Self.runID
    let elapsed = start.map { (DispatchTime.now().uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000 }
    queue.async { [self] in
      var line = date.ISO8601Format(.init(includingFractionalSeconds: true)) + " " + event
      if let run { line += " run=\(run.uuidString)" }
      if let workflow { line += " workflow=\(Self.tag(workflow))" }
      if let step { line += " step=\(Self.tag(step))" }
      if let elapsed { line += " ms=\(elapsed)" }
      do {
        try append(Data((line + "\n").utf8), day: Int(date.timeIntervalSince1970 / 86400))
      } catch {
        file = nil
        Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "Diagnostics")
          .error("Could not write run diagnostics")
      }
    }
  }

  func close() {
    queue.sync { file = nil }
  }

  private static func tag(_ id: String) -> String {
    SHA256.hash(data: Data(id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  private func prepare(day: Int) throws {
    let manager = FileManager.default
    if day != currentDay {
      file = nil
      try manager.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700],
      )
      let attributes = try manager.attributesOfItem(atPath: directory.path)
      guard attributes[.type] as? FileAttributeType == .typeDirectory,
            attributes[.ownerAccountID] as? UInt32 == getuid(),
            let mode = attributes[.posixPermissions] as? Int,
            mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }

      for name in try manager.contentsOfDirectory(atPath: directory.path) {
        guard let match = name.wholeMatch(of: /runs-([0-9]+)(?:-previous)?\.log/),
              let stamp = Int(match.1), stamp < day - 6 else { continue }
        guard unlink(directory.appending(path: name).path) == 0 else { throw CocoaError(.fileWriteUnknown) }
      }
      currentDay = day
    }
  }

  private func append(_ data: Data, day: Int) throws {
    try prepare(day: day)
    let url = directory.appending(path: "runs-\(day).log")
    if file == nil { size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
    if size + data.count > limit {
      file = nil
      let previous = directory.appending(path: "runs-\(day)-previous.log")
      guard rename(url.path, previous.path) == 0 else { throw CocoaError(.fileWriteUnknown) }

      size = 0
    }
    if file == nil {
      let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
      guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }

      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_nlink == 1, info.st_mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }

      file = handle
    }
    try file?.write(contentsOf: data)
    size += data.count
  }
}
