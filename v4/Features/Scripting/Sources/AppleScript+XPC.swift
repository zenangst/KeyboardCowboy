import Foundation
import os
import System

@objc private protocol ScriptEndpoint {
  func execute(
    _ data: Data, kind: Int, id: UUID, deadline: UInt64, reply: @escaping @Sendable (Bool, String?) -> Void,
  )
  func cancel(_ id: UUID)
}

private enum Payload: Int {
  case inline, compiled, file

  func accepts(_ data: Data) -> Bool {
    !data.isEmpty && data.count <= AppleScript.FileSourceSnapshot.maximumByteCount &&
      (self == .compiled || !data.contains(0))
  }
}

private func requirement(_ identifier: String, team: String) -> String {
  "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
}

public extension AppleScript {
  @MainActor final class XPC {
    public enum Failure: Error {
      case busy, invalidPayload, executionFailed, unconfirmed
    }

    private struct Pending {
      let id: UUID
      let reply: CheckedContinuation<String?, Error>
      var interruption: Error?
    }

    private let connection: NSXPCConnection
    private let timeoutSeconds: Int
    private var pending: Pending?
    private var stopping = false
    private var quitReply: (@MainActor () -> Void)?

    #if DEBUG || WINDOW_FOCUS_VALIDATION
      public private(set) var submissionCount = 0
      public private(set) var completionCount = 0
      public private(set) var interruptionCount = 0
      public var peerProcessID: pid_t { connection.processIdentifier }
      public var pendingProcessID: pid_t? { pending == nil ? nil : connection.processIdentifier }
    #endif

    public init(host: String, team: String, timeoutSeconds: Int = 120) {
      self.timeoutSeconds = min(120, max(1, timeoutSeconds))
      let service = host + ".AppleScriptExecutor"
      connection = NSXPCConnection(serviceName: service)
      connection.setCodeSigningRequirement(requirement(service, team: team))
      connection.remoteObjectInterface = NSXPCInterface(with: ScriptEndpoint.self)
      #if DEBUG || WINDOW_FOCUS_VALIDATION
        connection.interruptionHandler = { [weak self] in
          Task { @MainActor in self?.interruptionCount += 1 }
        }
      #endif
      connection.resume()
    }

    isolated deinit { connection.invalidate() }

    public func cancelCurrentRequest() {
      if let id = pending?.id { abort(id, error: CancellationError()) }
    }

    /// A pending request uses the same 500 ms cancellation bound as ordinary interruption.
    public func prepareToQuit(reply: @escaping @MainActor () -> Void) -> Bool {
      guard !stopping else { return false }

      stopping = true
      guard pending != nil else {
        connection.invalidate()
        return false
      }

      quitReply = reply
      cancelCurrentRequest()
      return true
    }

    func configure(_ routes: inout ScriptCommandDispatcher.Routes) {
      routes.appleScriptInline = { source, _ in try await self.send(Data(source.utf8), kind: .inline) }
      routes.appleScriptFile = { path, _ in try await self.send(Data(path.utf8), kind: .file) }
      routes.reviewedAppleScriptFile = { try await self.send($0.bytes, kind: .compiled) }
      routes.clearAppleScriptCache = {}
    }

    private func send(_ data: Data, kind: Payload) async throws -> String? {
      try Task.checkCancellation()
      guard !stopping else { throw CancellationError() }
      guard pending == nil else { throw Failure.busy }
      guard kind.accepts(data) else { throw Failure.invalidPayload }

      let id = UUID()
      let deadline = DispatchTime.now() + .seconds(timeoutSeconds)
      let expiry = ContinuousClock.now + .seconds(timeoutSeconds)
      let timer = Task {
        try await Task.sleep(until: expiry, clock: .continuous)
        abort(id, error: Failure.unconfirmed)
      }
      defer { timer.cancel() }
      let output = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String?, Error>) in
          pending = Pending(id: id, reply: reply)
          if Task.isCancelled {
            finish(id, result: .failure(CancellationError()))
          } else {
            submit(data, kind: kind, id: id, deadline: deadline.uptimeNanoseconds)
          }
        }
      } onCancel: {
        Task { @MainActor in self.abort(id, error: CancellationError()) }
      }
      try Task.checkCancellation()
      return output
    }

    private func submit(_ data: Data, kind: Payload, id: UUID, deadline: UInt64) {
      let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
        Task { @MainActor in self?.finish(id, result: .failure(Failure.unconfirmed)) }
      }
      guard let endpoint = proxy as? ScriptEndpoint else {
        finish(id, result: .failure(Failure.unconfirmed))
        return
      }

      #if DEBUG || WINDOW_FOCUS_VALIDATION
        submissionCount += 1
      #endif
      endpoint.execute(data, kind: kind.rawValue, id: id, deadline: deadline) { [weak self] success, output in
        Task { @MainActor in
          if DispatchTime.now().uptimeNanoseconds >= deadline {
            self?.finish(id, result: .failure(Failure.unconfirmed))
          } else if success, (output?.utf8.count ?? 0) <= FileSourceSnapshot.maximumByteCount {
            self?.finish(id, result: .success(output))
          } else {
            self?.finish(id, result: .failure(Failure.executionFailed))
          }
        }
      }
    }

    private func abort(_ id: UUID, error: Error) {
      guard pending?.id == id, pending?.interruption == nil else { return }

      pending?.interruption = error
      let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in }
      (proxy as? ScriptEndpoint)?.cancel(id)
      // Let XPC report the interrupted request before admitting a new one, but never depend on a reply.
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(500))
        self?.finish(id, result: .failure(error))
      }
    }

    private func finish(_ id: UUID, result: Result<String?, Error>) {
      guard let current = pending, current.id == id else { return }

      pending = nil
      #if DEBUG || WINDOW_FOCUS_VALIDATION
        completionCount += 1
      #endif
      if let interruption = current.interruption {
        current.reply.resume(throwing: interruption)
      } else {
        current.reply.resume(with: result)
      }
      if let reply = quitReply {
        quitReply = nil
        connection.invalidate()
        reply()
      }
    }
  }

  final class XPCService: NSObject, NSXPCListenerDelegate, ScriptEndpoint, Sendable {
    private let clientRequirement: String
    private let active = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    public init(host: String, team: String) {
      clientRequirement = requirement(host, team: team)
    }

    public func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
      connection.setCodeSigningRequirement(clientRequirement)
      connection.exportedInterface = NSXPCInterface(with: ScriptEndpoint.self)
      connection.exportedObject = self
      connection.resume()
      return true
    }

    func cancel(_ id: UUID) {
      // NSAppleScript cannot be interrupted on its blocked main thread.
      active.withLock { current in
        if current == id { _exit(0) }
      }
    }

    func execute(
      _ data: Data, kind: Int, id: UUID, deadline: UInt64, reply: @escaping @Sendable (Bool, String?) -> Void,
    ) {
      let limit = DispatchTime(uptimeNanoseconds: deadline)
      guard let payload = Payload(rawValue: kind), payload.accepts(data),
            limit > .now(), limit <= .now() + .seconds(120),
            active.withLock({ current in
              guard current == nil else { return false }

              current = id
              return true
            })
      else {
        reply(false, nil)
        return
      }

      // Also stop if the owning Service disappears before its cancellation reaches us.
      NSXPCConnection.current()?.invalidationHandler = { [weak self] in self?.cancel(id) }
      let watchdog = DispatchWorkItem { [weak self] in self?.cancel(id) }
      DispatchQueue.global().asyncAfter(deadline: limit, execute: watchdog)
      Task { @MainActor in
        guard DispatchTime.now() < limit else {
          cancel(id)
          return
        }

        let result = Result { try Self.run(data, kind: payload) }
        active.withLock { $0 = nil }
        watchdog.cancel()
        if case let .success(output) = result, (output?.utf8.count ?? 0) <= FileSourceSnapshot.maximumByteCount {
          reply(true, output)
        } else {
          reply(false, nil)
        }
      }
    }

    @MainActor private static func run(_ data: Data, kind: Payload) throws -> String? {
      let executor = Executor(.production)
      if kind == .compiled {
        return try executor.executeReviewed(CompiledFileSnapshot(path: "", bytes: data))
      }
      guard let text = String(data: data, encoding: .utf8) else { throw XPC.Failure.invalidPayload }

      if kind == .inline { return try executor.execute(text, key: "inline") }
      return try executor.execute(FilePath(text), key: "file")
    }
  }
}
