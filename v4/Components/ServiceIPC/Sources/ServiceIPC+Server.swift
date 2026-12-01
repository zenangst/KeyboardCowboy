import Darwin
import Dispatch
import Foundation

public extension ServiceIPC {
  /// One bounded read-only request per connection, handled on a private queue.
  final class Server {
    private let source: any DispatchSourceRead

    public init(
      at endpoint: Endpoint,
      workflowList: @escaping @Sendable () -> WorkflowList? = { nil },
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
        defer { close(client) }
        try? Self.handle(client, status: status, workflowList: workflowList)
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

    private static func handle(_ client: Int32, status: () -> Status, workflowList: () -> WorkflowList?) throws {
      try Socket.configure(client)
      try Socket.verifyPeer(client)
      let deadline = DispatchTime.now() + .seconds(2)
      let bytes = try Socket.receive(client, deadline: deadline)
      let request = try? JSONDecoder().decode(Request.self, from: bytes)
      let response = answer(request, status: status, workflowList: workflowList)
      let limit = response.workflowList == nil ? Method.status.responseLimit : Method.workflowList.responseLimit
      do {
        try Socket.send(response, to: client, deadline: deadline, limit: limit)
      } catch Failure.responseTooLarge {
        try Socket.send(Response.failed(.responseTooLarge, requestID: response.requestID), to: client, deadline: deadline)
      }
    }

    private static func answer(_ request: Request?, status: () -> Status, workflowList: () -> WorkflowList?) -> Response {
      guard let request else { return .failed(.invalidRequest) }
      guard request.protocolVersion == protocolVersion else {
        return .failed(.protocolMismatch, requestID: request.requestID)
      }
      switch Method(rawValue: request.method) {
      case .status:
        return Response(protocolVersion: protocolVersion, requestID: request.requestID,
                        status: status(), workflowList: nil, error: nil)
      case .workflowList:
        guard let list = workflowList() else {
          return .failed(.noConfigurationSnapshot, requestID: request.requestID)
        }
        return Response(protocolVersion: protocolVersion, requestID: request.requestID,
                        status: nil, workflowList: list, error: nil)
      case nil:
        return .failed(.unsupportedMethod, requestID: request.requestID)
      }
    }
  }
}
