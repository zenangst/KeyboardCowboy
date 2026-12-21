import Darwin
import Foundation
import RuntimeEnvironment

public extension ProcessSystem {
  final class Process {
    public static let standardOutputCaptureLimit = 64 * 1024 * 1024
    public static let standardErrorCaptureLimit = 64 * 1024 * 1024

    enum Mode {
      case production(Foundation.Process)
      #if DEBUG
        case testing(Storage)
      #endif
    }

    let mode: Mode
    public let launchStyle: LaunchStyle

    public var arguments: [String]? {
      get {
        switch mode {
        case let .production(process): process.arguments
        #if DEBUG
          case let .testing(storage): storage.arguments
        #endif
        }
      }
      set {
        switch mode {
        case let .production(process): process.arguments = newValue
        #if DEBUG
          case let .testing(storage): storage.arguments = newValue
        #endif
        }
      }
    }

    public var currentDirectoryURL: URL? {
      get {
        switch mode {
        case let .production(process): process.currentDirectoryURL
        #if DEBUG
          case let .testing(storage): storage.currentDirectoryURL
        #endif
        }
      }
      set {
        switch mode {
        case let .production(process): process.currentDirectoryURL = newValue
        #if DEBUG
          case let .testing(storage): storage.currentDirectoryURL = newValue
        #endif
        }
      }
    }

    public var executableURL: URL? {
      get {
        switch mode {
        case let .production(process): process.executableURL
        #if DEBUG
          case let .testing(storage): storage.executableURL
        #endif
        }
      }
      set {
        switch mode {
        case let .production(process): process.executableURL = newValue
        #if DEBUG
          case let .testing(storage): storage.executableURL = newValue
        #endif
        }
      }
    }

    public var environment: [String: String]? {
      get {
        switch mode {
        case let .production(process): process.environment
        #if DEBUG
          case let .testing(storage): storage.environment
        #endif
        }
      }
      set {
        switch mode {
        case let .production(process): process.environment = newValue
        #if DEBUG
          case let .testing(storage): storage.environment = newValue
        #endif
        }
      }
    }

    public var standardError: ProcessSystem.Pipe? {
      didSet {
        guard case let .production(process) = mode else {
          return
        }

        switch standardError?.mode {
        case let .production(pipe):
          process.standardError = pipe
        default:
          process.standardError = standardError
        }
      }
    }

    public var standardOutput: ProcessSystem.Pipe? {
      didSet {
        guard case let .production(process) = mode else { return }

        switch standardOutput?.mode {
        case let .production(pipe):
          process.standardOutput = pipe
        default:
          process.standardOutput = standardOutput
        }
      }
    }

    public let source: String

    /// Available after the process has exited.
    public var terminationStatus: Int32 {
      switch mode {
      case let .production(process): return process.terminationStatus
      #if DEBUG
        case .testing:
          Testing.mock.observeTerminationStatus?()
          return Testing.mock.terminationStatus
      #endif
      }
    }

    public var terminationReason: Foundation.Process.TerminationReason {
      switch mode {
      case let .production(process): process.terminationReason
      #if DEBUG
        case .testing: Testing.mock.terminationReason
      #endif
      }
    }

    public init(_ env: RuntimeEnvironment.Mode, launchStyle: LaunchStyle) {
      source = launchStyle.source
      self.launchStyle = launchStyle

      mode = switch env {
      case .production: .production(Foundation.Process())
      #if DEBUG
        case .testing: .testing(Storage())
      #endif
      }
    }

    public func run() throws {
      switch mode {
      case let .production(process):
        try process.run()
      #if DEBUG
        case let .testing(storage):
          Testing.mock.observeLaunch?(LaunchConfiguration(
            arguments: storage.arguments,
            currentDirectoryURL: storage.currentDirectoryURL,
            environment: storage.environment,
            executableURL: storage.executableURL,
          ))
          try Testing.mock.run?()
      #endif
      }
    }

    public func waitUntilExit() {
      switch mode {
      case let .production(process):
        process.waitUntilExit()
      #if DEBUG
        case .testing:
          Testing.mock.waitUntilExit?()
      #endif
      }
    }

    /// Captures both streams concurrently in memory, without limits or cancellation
    /// checks. Waits for EOF (including inherited pipe handles) and reaps the child.
    public func runAndCaptureOutputUnbounded() throws -> (stdout: Data?, stderr: Data?) {
      try runAndCaptureOutputUnbounded { handle, _ in try handle.readToEnd() }
    }

    func runAndCaptureOutputUnbounded(
      read: @escaping @Sendable (Foundation.FileHandle, Int) throws -> Data?,
    ) throws -> (stdout: Data?, stderr: Data?) {
      #if DEBUG
        if case .testing = mode {
          try run()
          defer { waitUntilExit() }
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
          return (stdout, stderr)
        }
      #endif
      guard case let .production(child) = mode,
            case let .production(stdout) = standardOutput?.mode,
            case let .production(stderr) = standardError?.mode
      else {
        throw CocoaError(.fileReadUnknown)
      }

      try run()
      defer {
        standardOutput?.closeReading()
        standardError?.closeReading()
      }
      let reads = UnboundedStreamReads(process: child)
      let group = DispatchGroup()
      for (index, handle) in [stdout.fileHandleForReading, stderr.fileHandleForReading].enumerated() {
        group.enter()
        DispatchQueue.global().async {
          reads.capture(at: index) { try read(handle, index) }
          group.leave()
        }
      }
      group.wait()
      child.waitUntilExit()
      let result = try reads.results()
      return (result[0], result[1])
    }
  }
}

private final class UnboundedStreamReads: @unchecked Sendable {
  private let lock = NSLock()
  private let process: Foundation.Process
  private var data: [Data?] = [nil, nil]
  private var error: (any Error)?

  init(process: Foundation.Process) { self.process = process }

  func capture(at index: Int, read: () throws -> Data?) {
    do {
      let value = try read()
      lock.lock()
      data[index] = value
      lock.unlock()
    } catch {
      lock.lock()
      if self.error == nil {
        self.error = error
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
      lock.unlock()
    }
  }

  func results() throws -> [Data?] {
    lock.lock()
    defer { lock.unlock() }
    if let error { throw error }
    return data
  }
}
