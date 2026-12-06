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

  /// Submits a workflow. A detached reply acknowledges acceptance.
  /// Detachment and required tracking need a caller-supplied ID. Tracking defaults to required when an ID is supplied.
  /// Set `requireTracking` to false to use the legacy blocking method with a supplied ID.
  /// Tracked and detached IDs are reserved for the current Service session, up to its reservation limit.
  static func runWorkflow(
    _ id: String, detach: Bool = false, requestID: UUID? = nil, requireTracking: Bool? = nil, at endpoint: Endpoint,
  ) throws -> Response {
    let tracked = requireTracking ?? (requestID != nil)
    let method: Method = if detach { .workflowRunDetached } else if tracked { .workflowRunTracked } else { .workflowRun }
    return try request(method, at: endpoint, requestID: requestID, workflowID: id)
  }

  static func commandList(at endpoint: Endpoint) throws -> Response {
    try request(.commandList, at: endpoint)
  }

  static func windowList(_ scope: WindowScope, at endpoint: Endpoint) throws -> Response {
    try request(.windowList, at: endpoint, windowScope: scope)
  }

  static func windowGet(_ id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.windowGet, at: endpoint, windowID: id)
  }

  static func windowList(onDisplay id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.windowListOnDisplay, at: endpoint, displayID: id)
  }

  static func windowList(onSpace id: UInt64, at endpoint: Endpoint) throws -> Response {
    try request(.windowListOnSpace, at: endpoint, spaceID: id)
  }

  static func displayList(at endpoint: Endpoint) throws -> Response {
    try request(.displayList, at: endpoint)
  }

  static func displayGet(_ id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.displayGet, at: endpoint, displayID: id)
  }

  static func spaceList(at endpoint: Endpoint) throws -> Response {
    try request(.spaceList, at: endpoint)
  }

  static func spaceGet(_ id: UInt64, at endpoint: Endpoint) throws -> Response {
    try request(.spaceGet, at: endpoint, spaceID: id)
  }

  static func spaceList(onDisplay id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.spaceListOnDisplay, at: endpoint, displayID: id)
  }

  /// Submits a command. Detached runs cannot request stdout.
  /// Detachment and required tracking need a caller-supplied ID. Tracking defaults to required when an ID is supplied.
  /// Set `requireTracking` to false to use the legacy blocking method with a supplied ID.
  /// Tracked and detached IDs are reserved for the current Service session, up to its reservation limit.
  static func runCommand(
    _ id: String, argument: String? = nil, applicationBundleID: String? = nil,
    includeOutput: Bool = false, detach: Bool = false, requestID: UUID? = nil, requireTracking: Bool? = nil,
    at endpoint: Endpoint,
  ) throws -> Response {
    guard !detach || !includeOutput else { throw Failure.invalidRequest }
    let tracked = requireTracking ?? (requestID != nil)
    let method: Method = if detach {
      .commandRunDetached
    } else if includeOutput {
      tracked ? .commandRunWithOutputTracked : .commandRunWithOutput
    } else if applicationBundleID != nil {
      tracked ? .commandRunInAppTracked : .commandRunInApp
    } else {
      tracked ? .commandRunTracked : .commandRun
    }
    return try request(
      method, at: endpoint, requestID: requestID, commandID: id, commandArgument: argument,
      applicationBundleID: applicationBundleID,
    )
  }

  /// Looks up a run in the current Service session without returning stdout.
  static func runStatus(_ runID: UUID, at endpoint: Endpoint) throws -> Response {
    try request(.runStatus, at: endpoint, runID: runID)
  }

  /// Requests cooperative cancellation and returns the run's current state.
  static func cancelRun(_ runID: UUID, at endpoint: Endpoint) throws -> Response {
    try request(.runCancel, at: endpoint, runID: runID)
  }

  private static func request(
    _ method: Method, at endpoint: Endpoint, requestID: UUID? = nil, workflowID: String? = nil,
    commandID: String? = nil, commandArgument: String? = nil, applicationBundleID: String? = nil,
    windowScope: WindowScope? = nil, runID: UUID? = nil,
    displayID: UInt32? = nil, spaceID: UInt64? = nil, windowID: UInt32? = nil,
  ) throws -> Response {
    guard !method.reservesRunID || requestID != nil else { throw Failure.invalidRequest }
    guard displayID != 0, spaceID != 0, windowID != 0 else { throw Failure.invalidRequest }
    let request = Request(
      protocolVersion: protocolVersion, requestID: requestID ?? UUID(), method: method.rawValue,
      workflowID: workflowID, commandID: commandID, commandArgument: commandArgument,
      applicationBundleID: applicationBundleID, windowScope: windowScope, runID: runID,
      displayID: displayID, spaceID: spaceID, windowID: windowID,
    )
    let frame: Data
    do {
      frame = try Socket.encodeFrame(request)
    } catch Failure.responseTooLarge {
      throw Failure.invalidRequest
    }

    try endpoint.validateDirectory(create: false)
    let descriptor = try Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    try Socket.verifyPeer(descriptor)
    try Socket.sendFrame(frame, to: descriptor, deadline: deadline)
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
    if response.displayList != nil { payloads.append(.displayList) }
    if response.spaceList != nil { payloads.append(.spaceList) }
    if let run = response.run {
      guard run.id == (request.runID ?? request.requestID) else { throw Failure.invalidResponse }
      payloads.append(.runStatus)
    }
    let responseMethod = switch method {
    case .workflowRunTracked: Method.workflowRun
    case .commandRunInApp, .commandRunWithOutput, .commandRunTracked, .commandRunInAppTracked,
         .commandRunWithOutputTracked: Method.commandRun
    case .workflowRunDetached, .commandRunDetached, .runCancel: Method.runStatus
    case .displayGet: Method.displayList
    case .spaceGet, .spaceListOnDisplay: Method.spaceList
    case .windowGet, .windowListOnDisplay, .windowListOnSpace: Method.windowList
    default: method
    }
    guard response.error == nil ? payloads == [responseMethod] : payloads.isEmpty else { throw Failure.invalidResponse }
    let expectsOutput = method.includesCommandOutput && response.commandRun == .succeeded
    guard expectsOutput == (response.commandOutput != nil) else { throw Failure.invalidResponse }

    return response
  }
}
