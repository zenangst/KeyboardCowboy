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
    let method: Method = if detach { .workflowRunDetached } else if tracked {
      .workflowRunTracked
    } else { .workflowRun }
    return try request(method, at: endpoint, requestID: requestID, workflowID: id)
  }

  /// Runs a workflow only from the given default configuration snapshot, without a focus handoff.
  static func runEditorWorkflow(
    _ id: String, configurationDigest: Data, at endpoint: Endpoint,
  ) throws -> RunOutcome {
    guard !id.isEmpty, configurationDigest.count == 32 else { throw Failure.invalidRequest }

    let response = try request(
      .editorWorkflowRun, at: endpoint, workflowID: id, configurationDigest: configurationDigest,
    )
    if let error = response.error { throw error }
    guard let outcome = response.workflowRun else { throw Failure.invalidResponse }

    return outcome
  }

  static func commandList(at endpoint: Endpoint) throws -> Response {
    try request(.commandList, at: endpoint)
  }

  static func windowList(_ scope: WindowScope, at endpoint: Endpoint) throws -> Response {
    try request(.windowList, at: endpoint, windowScope: scope)
  }

  static func windowCurrent(at endpoint: Endpoint) throws -> Response {
    try request(.windowCurrent, at: endpoint)
  }

  static func windowMouse(at endpoint: Endpoint) throws -> Response {
    try request(.windowMouse, at: endpoint)
  }

  static func spaceMouse(at endpoint: Endpoint) throws -> Response {
    try request(.spaceMouse, at: endpoint)
  }

  static func displayPosition(_ position: DisplayPosition, at endpoint: Endpoint) throws -> Response {
    try request(.displayPosition, at: endpoint, selector: position.rawValue)
  }

  static func windowGet(_ id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.windowGet, at: endpoint, windowID: id)
  }

  /// Requests exactly the specified fields for one window. Unavailable optional fields are returned as null.
  static func windowDetails(_ id: UInt32, fields: [WindowField], at endpoint: Endpoint) throws -> Response {
    guard WindowField.isValidSelection(fields) else { throw Failure.invalidRequest }

    return try request(.windowDetails, at: endpoint, windowID: id, windowFields: fields)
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

  static func displayCurrent(at endpoint: Endpoint) throws -> Response {
    try request(.displayCurrent, at: endpoint)
  }

  /// Looks up a display by its one-based index in the Service's display order.
  static func displayAtIndex(_ index: UInt32, at endpoint: Endpoint) throws -> Response {
    guard index > 0 else { throw Failure.invalidRequest }

    return try request(.displayAtIndex, at: endpoint, index: index)
  }

  /// Selects one display in the Service's display order.
  static func displayOrdered(_ selector: OrderedSelector, at endpoint: Endpoint) throws -> Response {
    try request(.displayOrdered, at: endpoint, selector: selector.rawValue)
  }

  static func displayList(onSpace id: UInt64, at endpoint: Endpoint) throws -> Response {
    try request(.displayListOnSpace, at: endpoint, spaceID: id)
  }

  static func displayList(onWindow id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.displayListOnWindow, at: endpoint, windowID: id)
  }

  static func displayGet(_ id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.displayGet, at: endpoint, displayID: id)
  }

  static func spaceList(at endpoint: Endpoint) throws -> Response {
    try request(.spaceList, at: endpoint)
  }

  static func spaceCurrent(at endpoint: Endpoint) throws -> Response {
    try request(.spaceCurrent, at: endpoint)
  }

  /// Looks up a Space by its one-based index in the Service's Space order.
  static func spaceAtIndex(_ index: UInt32, at endpoint: Endpoint) throws -> Response {
    guard index > 0 else { throw Failure.invalidRequest }

    return try request(.spaceAtIndex, at: endpoint, index: index)
  }

  /// Selects one Space in the Service's Space order.
  static func spaceOrdered(_ selector: OrderedSelector, at endpoint: Endpoint) throws -> Response {
    try request(.spaceOrdered, at: endpoint, selector: selector.rawValue)
  }

  static func spaceGet(_ id: UInt64, at endpoint: Endpoint) throws -> Response {
    try request(.spaceGet, at: endpoint, spaceID: id)
  }

  static func spaceList(onDisplay id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.spaceListOnDisplay, at: endpoint, displayID: id)
  }

  static func spaceList(forWindow id: UInt32, at endpoint: Endpoint) throws -> Response {
    try request(.spaceListForWindow, at: endpoint, windowID: id)
  }

  /// Requests exactly the specified inventory columns. Unavailable optional fields are returned as null.
  static func projectInventory(
    _ query: InventoryListQuery,
    fields: [String],
    at endpoint: Endpoint,
  ) throws -> Response {
    guard query.isValid(fields: fields) else { throw Failure.invalidRequest }

    return try request(.inventoryProject, at: endpoint, projection: (query, fields))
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

  private struct OutgoingRequest: Encodable {
    let request: Request
    let fields: [String]?
    let query: InventoryListQuery?
    let selector: String?

    private enum CodingKeys: String, CodingKey { case fields, query, selector }

    func encode(to encoder: Encoder) throws {
      try request.encode(to: encoder)
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encodeIfPresent(fields, forKey: .fields)
      try container.encodeIfPresent(query, forKey: .query)
      try container.encodeIfPresent(selector, forKey: .selector)
    }
  }

  private typealias ProjectionSelection = (query: InventoryListQuery, fields: [String])

  private static func request(
    _ method: Method, at endpoint: Endpoint, requestID: UUID? = nil, workflowID: String? = nil,
    commandID: String? = nil, commandArgument: String? = nil, applicationBundleID: String? = nil,
    windowScope: WindowScope? = nil, runID: UUID? = nil,
    displayID: UInt32? = nil, spaceID: UInt64? = nil, windowID: UInt32? = nil, windowFields: [WindowField]? = nil,
    projection: ProjectionSelection? = nil, index: UInt32? = nil, selector: String? = nil,
    configurationDigest: Data? = nil,
  ) throws -> Response {
    guard !method.reservesRunID || requestID != nil, displayID != 0, spaceID != 0,
          windowID != 0 else { throw Failure.invalidRequest }

    let request = Request(
      protocolVersion: protocolVersion, requestID: requestID ?? UUID(), method: method.rawValue,
      workflowID: workflowID, commandID: commandID, commandArgument: commandArgument,
      applicationBundleID: applicationBundleID, windowScope: windowScope, runID: runID,
      displayID: displayID, spaceID: spaceID, windowID: windowID, index: index,
      configurationDigest: configurationDigest,
    )
    let frame: Data
    do {
      frame = try Socket.encodeFrame(OutgoingRequest(
        request: request, fields: windowFields?.map(\.rawValue) ?? projection?.fields,
        query: projection?.query, selector: selector,
      ))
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
      let bytes = try Socket.receive(descriptor, deadline: replyDeadline, limit: method.responseLimit)
      return try readResponse(bytes, for: request, method: method, windowFields: windowFields, projection: projection)
    } catch {
      if let unknown = method.unknownOutcome { throw unknown }
      throw error
    }
  }

  private static func readResponse(
    _ bytes: Data, for request: Request, method: Method, windowFields: [WindowField]?, projection: ProjectionSelection?,
  ) throws -> Response {
    guard let response = try? JSONDecoder().decode(Response.self, from: bytes),
          response.requestID == request.requestID else { throw Failure.invalidResponse }
    guard response.protocolVersion == protocolVersion else { throw Failure.protocolMismatch }

    var payloads = try inventoryPayloads(response, for: request, method: method,
                                         windowFields: windowFields, projection: projection)
    payloads += commandAndWorkflowPayloads(response)
    if let run = response.run {
      guard run.id == (request.runID ?? request.requestID) else { throw Failure.invalidResponse }

      payloads.append(.runStatus)
    }

    let responseMethod = responseMethod(for: method)
    guard response.error == nil ? payloads == [responseMethod] : payloads.isEmpty else { throw Failure.invalidResponse }

    let expectsOutput = method.includesCommandOutput && response.commandRun == .succeeded
    guard expectsOutput == (response.commandOutput != nil) else { throw Failure.invalidResponse }

    return response
  }

  private static func commandAndWorkflowPayloads(_ response: Response) -> [Method] {
    var payloads: [Method] = []
    if response.status != nil { payloads.append(.status) }
    if response.workflowList != nil { payloads.append(.workflowList) }
    if response.workflowRun != nil { payloads.append(.workflowRun) }
    if response.commandList != nil { payloads.append(.commandList) }
    if response.commandRun != nil { payloads.append(.commandRun) }
    return payloads
  }

  private static func responseMethod(for method: Method) -> Method {
    switch method {
    case .workflowRunTracked, .editorWorkflowRun: Method.workflowRun
    case .commandRunInApp, .commandRunWithOutput, .commandRunTracked, .commandRunInAppTracked,
         .commandRunWithOutputTracked: Method.commandRun
    case .workflowRunDetached, .commandRunDetached, .runCancel: Method.runStatus
    case .displayGet, .displayListOnSpace, .displayListOnWindow, .displayCurrent, .displayAtIndex,
         .displayOrdered, .displayPosition: Method.displayList
    case .spaceGet, .spaceListOnDisplay, .spaceListForWindow, .spaceCurrent, .spaceAtIndex,
         .spaceOrdered, .spaceMouse: Method.spaceList
    case .windowGet, .windowListOnDisplay, .windowListOnSpace, .windowCurrent, .windowMouse: Method.windowList
    default: method
    }
  }

  private static func inventoryPayloads(
    _ response: Response, for request: Request, method: Method,
    windowFields: [WindowField]?, projection: ProjectionSelection?,
  ) throws -> [Method] {
    var payloads: [Method] = []
    if let windows = response.windowList {
      guard method != .windowMouse || windows.isValidPointerResult else { throw Failure.invalidResponse }

      payloads.append(.windowList)
    }
    if let details = response.windowDetails {
      guard let windowID = request.windowID, let windowFields,
            details.matches(windowID, requestedFields: windowFields) else { throw Failure.invalidResponse }

      payloads.append(.windowDetails)
    }
    let requiresSingleResult = method.isIndexQuery || method.isOrderedQuery || method.isPositionQuery

    if let displays = response.displayList {
      guard !requiresSingleResult || displays.isValidSingleResult else { throw Failure.invalidResponse }

      payloads.append(.displayList)
    }

    if let spaces = response.spaceList {
      guard !requiresSingleResult || spaces.isValidSingleResult else { throw Failure.invalidResponse }

      payloads.append(.spaceList)
    }

    if let inventory = response.inventoryProjection {
      guard let projection, inventory.matches(projection.query, fields: projection.fields)
      else { throw Failure.invalidResponse }

      payloads.append(.inventoryProject)
    }

    return payloads
  }
}
