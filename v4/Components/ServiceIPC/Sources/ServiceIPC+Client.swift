import Darwin
import Dispatch
import Foundation

public extension ServiceIPC {
  static func status(at endpoint: Endpoint) throws -> Response {
    try endpoint.validateDirectory(create: false)
    let descriptor = try Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    try Socket.verifyPeer(descriptor)

    let request = Request(protocolVersion: protocolVersion, requestID: UUID(), method: "status")
    try Socket.send(request, to: descriptor, deadline: deadline)
    let bytes = try Socket.receive(descriptor, deadline: deadline)
    guard let response = try? JSONDecoder().decode(Response.self, from: bytes),
          response.requestID == request.requestID else { throw Failure.invalidResponse }
    guard response.protocolVersion == protocolVersion else { throw Failure.protocolMismatch }
    guard (response.status == nil) != (response.error == nil) else { throw Failure.invalidResponse }
    return response
  }
}
