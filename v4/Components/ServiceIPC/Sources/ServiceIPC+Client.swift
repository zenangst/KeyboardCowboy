import Darwin
import Dispatch
import Foundation

public extension ServiceIPC {
  static func status(at endpoint: Endpoint) throws -> Response {
    try request(.status, at: endpoint)
  }

  static func workflowList(at endpoint: Endpoint) throws -> Response {
    try request(.workflowList, at: endpoint)
  }

  static func runWorkflow(_ id: String, at endpoint: Endpoint) throws -> Response {
    try request(.workflowRun, at: endpoint, workflowID: id)
  }

  private static func request(_ method: Method, at endpoint: Endpoint, workflowID: String? = nil) throws -> Response {
    try endpoint.validateDirectory(create: false)
    let descriptor = try Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    try Socket.verifyPeer(descriptor)

    let request = Request(protocolVersion: protocolVersion, requestID: UUID(), method: method.rawValue, workflowID: workflowID)
    try Socket.send(request, to: descriptor, deadline: deadline)
    do {
      let replyDeadline = method == .workflowRun ? DispatchTime.now() + .seconds(10) : deadline
      return try readResponse(for: request, method: method, from: descriptor, deadline: replyDeadline)
    } catch where method == .workflowRun {
      throw Failure.workflowOutcomeUnknown
    }
  }

  private static func readResponse(
    for request: Request, method: Method, from descriptor: Int32, deadline: DispatchTime,
  ) throws -> Response {
    let bytes = try Socket.receive(descriptor, deadline: deadline, limit: method.responseLimit)
    guard let response = try? JSONDecoder().decode(Response.self, from: bytes),
          response.requestID == request.requestID else { throw Failure.invalidResponse }
    guard response.protocolVersion == protocolVersion else { throw Failure.protocolMismatch }
    switch (method, response.status, response.workflowList, response.workflowRun, response.error) {
    case (.status, .some, nil, nil, nil), (.workflowList, nil, .some, nil, nil),
         (.workflowRun, nil, nil, .some, nil), (_, nil, nil, nil, .some):
      break
    default: throw Failure.invalidResponse
    }
    return response
  }
}
