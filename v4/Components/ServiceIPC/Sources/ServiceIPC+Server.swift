import Darwin
import Dispatch
import Foundation

public extension ServiceIPC {
  /// One bounded read-only request per connection, handled on a private queue.
  final class Server {
    private let source: any DispatchSourceRead

    public init(at endpoint: Endpoint, status: @escaping @Sendable () -> Status) throws {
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
        try? Self.handle(client, status: status)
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

    private static func handle(_ client: Int32, status: () -> Status) throws {
      try Socket.configure(client)
      try Socket.verifyPeer(client)
      let deadline = DispatchTime.now() + .seconds(2)
      let bytes = try Socket.receive(client, deadline: deadline)
      let request = try? JSONDecoder().decode(Request.self, from: bytes)
      let response = answer(request, status: status)
      try Socket.send(response, to: client, deadline: deadline)
    }

    static func answer(_ request: Request?, status: () -> Status) -> Response {
      guard let request else { return .failed(.invalidRequest) }
      guard request.protocolVersion == protocolVersion else {
        return .failed(.protocolMismatch, requestID: request.requestID)
      }
      guard request.method == "status" else {
        return .failed(.unsupportedMethod, requestID: request.requestID)
      }
      return Response(protocolVersion: protocolVersion, requestID: request.requestID, status: status(), error: nil)
    }
  }
}
