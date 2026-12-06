import Darwin
import Dispatch
import Foundation

public extension ServiceIPC {
  /// One bounded request per connection. Execution does not block the listener.
  final class Server {
    public typealias RunWorkflow = @Sendable (String) async throws(Failure) -> RunOutcome
    public typealias RunCommand = @Sendable (CommandID, String?, String?, Bool) async throws(Failure) -> CommandResult
    public typealias ListWindows = @Sendable (WindowScope) async throws(Failure) -> WindowList
    private typealias Execution = @Sendable () async throws -> Response

    private let source: any DispatchSourceRead

    public init(
      at endpoint: Endpoint,
      workflowList: @escaping @Sendable () -> WorkflowList? = { nil },
      runWorkflow: RunWorkflow? = nil,
      runCommand: RunCommand? = nil,
      listWindows: ListWindows? = nil,
      status: @escaping @Sendable () -> Status,
    ) throws {
      let lock = try endpoint.lockListener()
      let descriptor: Int32
      do {
        try endpoint.removeStaleSocket()
        descriptor = try Socket.open()
      } catch {
        close(lock)
        throw error
      }

      var bound = false
      do {
        guard try Socket.withAddress(endpoint.socket, { bind(descriptor, $0, $1) }) == 0 else {
          throw Failure.transportError
        }

        bound = true
        guard chmod(endpoint.socket.path, 0o600) == 0, listen(descriptor, 8) == 0 else {
          throw Failure.transportError
        }
      } catch {
        close(descriptor)
        if bound { unlink(endpoint.socket.path) }
        close(lock)
        throw error
      }

      let queue = DispatchQueue(label: "ServiceIPC.Server")
      let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
      source.setEventHandler {
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { return }

        try? Self.handle(
          client, status: status, workflowList: workflowList, runWorkflow: runWorkflow, runCommand: runCommand,
          listWindows: listWindows,
        )
      }
      source.setCancelHandler {
        close(descriptor)
        unlink(endpoint.socket.path)
        close(lock)
      }
      self.source = source
      source.activate()
    }

    deinit { stop() }

    public func stop() { source.cancel() }

    private static func handle(
      _ client: Int32, status: () -> Status, workflowList: () -> WorkflowList?, runWorkflow: RunWorkflow?,
      runCommand: RunCommand?, listWindows: ListWindows?,
    ) throws {
      var handedOff = false
      defer { if !handedOff { close(client) } }
      try Socket.configure(client)
      try Socket.verifyPeer(client)
      let deadline = DispatchTime.now() + .seconds(2)
      let bytes = try Socket.receive(client, deadline: deadline)
      let request = try? JSONDecoder().decode(Request.self, from: bytes)
      if let request, request.protocolVersion == protocolVersion, let method = Method(rawValue: request.method) {
        let execute: Execution?
        do throws(Failure) {
          execute = try execution(
            for: request, method: method, runWorkflow: runWorkflow, runCommand: runCommand, listWindows: listWindows,
          )
        } catch {
          try Socket.send(Response.failed(error, requestID: request.requestID), to: client, deadline: deadline)
          return
        }
        if let execute {
          handedOff = true
          Task {
            defer { close(client) }
            let response: Response
            do {
              response = try await execute()
            } catch {
              response = .failed(error as? Failure ?? .transportError, requestID: request.requestID)
            }
            try? send(response, to: client, deadline: DispatchTime.now() + .seconds(2), limit: method.responseLimit)
          }
          return
        }
      }
      let supportsCommands = if case .some = runCommand { true } else { false }
      let response = answer(request, status: status, workflowList: workflowList, supportsCommands: supportsCommands)
      let limit = response.workflowList == nil ? Method.status.responseLimit : Method.workflowList.responseLimit
      try send(response, to: client, deadline: deadline, limit: limit)
    }

    private static func send(_ response: Response, to client: Int32, deadline: DispatchTime, limit: Int) throws {
      do {
        try Socket.send(response, to: client, deadline: deadline, limit: limit)
      } catch Failure.responseTooLarge {
        try Socket.send(Response.failed(.responseTooLarge, requestID: response.requestID), to: client, deadline: deadline)
      }
    }

    private static func execution(
      for request: Request, method: Method, runWorkflow: RunWorkflow?, runCommand: RunCommand?, listWindows: ListWindows?,
    ) throws(Failure) -> Execution? {
      guard method == .windowList || request.windowScope == nil else { throw .invalidRequest }
      guard method == .commandRunInApp || request.applicationBundleID == nil else { throw .invalidRequest }

      switch method {
      case .workflowRun:
        guard let runWorkflow else { throw .unsupportedMethod }
        guard let id = request.workflowID, !id.isEmpty, request.commandID == nil, request.commandArgument == nil
        else { throw .invalidRequest }

        return { Response(requestID: request.requestID, workflowRun: try await runWorkflow(id)) }
      case .commandRun, .commandRunInApp, .commandRunWithOutput:
        guard let runCommand else { throw .unsupportedMethod }
        guard let id = request.commandID, !id.isEmpty, request.workflowID == nil else { throw .invalidRequest }
        guard let command = CommandID(rawValue: id) else { throw .commandNotFound }

        let argument = request.commandArgument
        guard command.acceptsArgument(argument),
              argument.map({ !$0.isEmpty && $0.utf8.count <= 2048 && !$0.utf8.contains(0) }) ?? true
        else { throw .invalidRequest }

        let bundleID = request.applicationBundleID
        let includeOutput = method == .commandRunWithOutput
        guard !includeOutput || command == .runShortcut else { throw .invalidRequest }

        if method == .commandRunInApp {
          guard command.supportsApplicationBundleID, let bundleID, !bundleID.isEmpty,
                bundleID.utf8.count <= 255, !bundleID.utf8.contains(0) else { throw .invalidRequest }
        }

        return {
          let result = try await runCommand(command, argument, bundleID, includeOutput)
          let output: String?
          if includeOutput, result.outcome == .succeeded {
            guard let text = result.output else { throw Failure.shortcutOutputUnavailable }
            guard text.utf8.count <= method.responseLimit else { throw Failure.responseTooLarge }

            output = text
          } else {
            output = nil
          }
          return Response(requestID: request.requestID, commandRun: result.outcome, commandOutput: output)
        }
      case .windowList:
        guard let listWindows else { throw .unsupportedMethod }
        guard let scope = request.windowScope, request.workflowID == nil,
              request.commandID == nil, request.commandArgument == nil else { throw .invalidRequest }

        return { Response(requestID: request.requestID, windowList: try await listWindows(scope)) }
      case .status, .workflowList, .commandList:
        guard request.workflowID == nil, request.commandID == nil, request.commandArgument == nil
        else { throw .invalidRequest }

        return nil
      }
    }

    private static func answer(
      _ request: Request?, status: () -> Status, workflowList: () -> WorkflowList?, supportsCommands: Bool,
    ) -> Response {
      guard let request else { return .failed(.invalidRequest) }
      guard request.protocolVersion == protocolVersion else {
        return .failed(.protocolMismatch, requestID: request.requestID)
      }

      switch Method(rawValue: request.method) {
      case .status:
        return Response(requestID: request.requestID, status: status())
      case .workflowList:
        guard let list = workflowList() else {
          return .failed(.noConfigurationSnapshot, requestID: request.requestID)
        }

        return Response(requestID: request.requestID, workflowList: list)
      case .commandList where supportsCommands:
        return Response(requestID: request.requestID, commandList: CommandID.allCases.map(\.rawValue))
      default:
        return .failed(.unsupportedMethod, requestID: request.requestID)
      }
    }
  }
}
