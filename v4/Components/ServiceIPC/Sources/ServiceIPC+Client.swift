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

  static func commandList(at endpoint: Endpoint) throws -> Response {
    try request(.commandList, at: endpoint)
  }

  static func windowList(_ scope: WindowScope, at endpoint: Endpoint) throws -> Response {
    try request(.windowList, at: endpoint, windowScope: scope)
  }

  static func runCommand(
    _ id: String, argument: String? = nil, applicationBundleID: String? = nil, at endpoint: Endpoint,
  ) throws -> Response {
    try request(
      applicationBundleID == nil ? .commandRun : .commandRunInApp,
      at: endpoint, commandID: id, commandArgument: argument, applicationBundleID: applicationBundleID,
    )
  }

  private static func request(
    _ method: Method, at endpoint: Endpoint, workflowID: String? = nil, commandID: String? = nil,
    commandArgument: String? = nil, applicationBundleID: String? = nil, windowScope: WindowScope? = nil,
  ) throws -> Response {
    try endpoint.validateDirectory(create: false)
    let descriptor = try Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    try Socket.verifyPeer(descriptor)

    let request = Request(
      protocolVersion: protocolVersion, requestID: UUID(), method: method.rawValue,
      workflowID: workflowID, commandID: commandID, commandArgument: commandArgument,
      applicationBundleID: applicationBundleID, windowScope: windowScope,
    )
    try Socket.send(request, to: descriptor, deadline: deadline)
    do {
      let replyDeadline = method.unknownOutcome != nil ? DispatchTime.now() + .seconds(10) : deadline
      return try readResponse(for: request, method: method, from: descriptor, deadline: replyDeadline)
    } catch {
      if let unknown = method.unknownOutcome { throw unknown }
      throw error
    }
  }

  private static func readResponse(
    for request: Request, method: Method, from descriptor: Int32, deadline: DispatchTime,
  ) throws -> Response {
    let bytes = try Socket.receive(descriptor, deadline: deadline, limit: method.responseLimit)
    guard let response = try? JSONDecoder().decode(Response.self, from: bytes),
          response.requestID == request.requestID else { throw Failure.invalidResponse }
    guard response.protocolVersion == protocolVersion else { throw Failure.protocolMismatch }

    var payloads: [Method] = []
    if response.status != nil { payloads.append(.status) }
    if response.workflowList != nil { payloads.append(.workflowList) }
    if response.workflowRun != nil { payloads.append(.workflowRun) }
    if response.commandList != nil { payloads.append(.commandList) }
    if response.commandRun != nil { payloads.append(.commandRun) }
    if response.windowList != nil { payloads.append(.windowList) }
    let responseMethod = method == .commandRunInApp ? .commandRun : method
    guard response.error == nil ? payloads == [responseMethod] : payloads.isEmpty else { throw Failure.invalidResponse }

    return response
  }
}
