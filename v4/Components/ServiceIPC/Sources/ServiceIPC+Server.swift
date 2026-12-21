import Darwin
import Dispatch
import Foundation

public extension ServiceIPC {
  /// One bounded request per connection. Execution does not block the listener.
  final class Server {
    public typealias RunWorkflow = @Sendable (String) async throws(Failure) -> RunOutcome
    public typealias RunEditorWorkflow = @Sendable (String, Data) async throws(Failure) -> RunOutcome
    public typealias RunCommand = @Sendable (CommandID, String?, String?, Bool) async throws(Failure) -> CommandResult
    public typealias ListWindows = @Sendable (WindowScope) async throws(Failure) -> WindowList
    public typealias ListDisplays = @Sendable () async throws(Failure) -> DisplayList
    public typealias ListSpaces = @Sendable () async throws(Failure) -> SpaceList
    public typealias QueryDisplay = @Sendable (UInt32) async throws(Failure) -> DisplayList
    public typealias QuerySpaces = @Sendable (SpaceSelector) async throws(Failure) -> SpaceList
    public typealias QueryWindows = @Sendable (WindowSelector) async throws(Failure) -> WindowList
    public typealias QueryWindowDetails = @Sendable (UInt32, [WindowField]) async throws(Failure) -> WindowDetails
    public typealias QueryDisplayOwner = @Sendable (DisplayOwnerSelector) async throws(Failure) -> DisplayList
    public typealias QuerySpacesForWindow = @Sendable (UInt32) async throws(Failure) -> SpaceList
    public typealias ProjectInventory = @Sendable (InventoryListQuery, [String]) async throws(Failure)
      -> InventoryProjection
    typealias Operations = ServiceIPC.Operations
    typealias ExecutionResult = ServiceIPC.ExecutionResult
    typealias Execution = @Sendable () async throws(Failure) -> ExecutionResult

    private let source: any DispatchSourceRead
    private let operations: Operations

    public init(
      at endpoint: Endpoint,
      workflowList: @escaping @Sendable () -> WorkflowList? = { nil },
      runWorkflow: RunWorkflow? = nil,
      runEditorWorkflow: RunEditorWorkflow? = nil,
      runCommand: RunCommand? = nil,
      listWindows: ListWindows? = nil,
      listDisplays: ListDisplays? = nil,
      listSpaces: ListSpaces? = nil,
      queryDisplay: QueryDisplay? = nil,
      querySpaces: QuerySpaces? = nil,
      queryWindows: QueryWindows? = nil,
      queryWindowDetails: QueryWindowDetails? = nil,
      queryDisplayOwner: QueryDisplayOwner? = nil,
      querySpacesForWindow: QuerySpacesForWindow? = nil,
      projectInventory: ProjectInventory? = nil,
      currentDisplay: ListDisplays? = nil,
      currentSpace: ListSpaces? = nil,
      currentWindow: (@Sendable () async throws(Failure) -> WindowList)? = nil,
      displayAtIndex: (@Sendable (UInt32) async throws(Failure) -> DisplayList)? = nil,
      spaceAtIndex: (@Sendable (UInt32) async throws(Failure) -> SpaceList)? = nil,
      displayOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> DisplayList)? = nil,
      spaceOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> SpaceList)? = nil,
      displayPosition: (@Sendable (DisplayPosition) async throws(Failure) -> DisplayList)? = nil,
      spaceMouse: ListSpaces? = nil,
      windowMouse: (@Sendable () async throws(Failure) -> WindowList)? = nil,
      status: @escaping @Sendable () -> Status,
    ) throws {
      let (lock, descriptor) = try Self.listen(at: endpoint)
      let queue = DispatchQueue(label: "ServiceIPC.Server")
      let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
      let operations = Operations()
      let handlers = ServerHandlers(
        workflowList: workflowList, runWorkflow: runWorkflow,
        runEditorWorkflow: runEditorWorkflow, runCommand: runCommand,
        queries: .init(
          listWindows: listWindows,
          listDisplays: listDisplays,
          listSpaces: listSpaces,
          queryDisplay: queryDisplay,
          querySpaces: querySpaces,
          queryWindows: queryWindows,
          queryWindowDetails: queryWindowDetails,
          queryDisplayOwner: queryDisplayOwner,
          querySpacesForWindow: querySpacesForWindow,
          projectInventory: projectInventory,
          currentDisplay: currentDisplay,
          currentSpace: currentSpace,
          currentWindow: currentWindow,
          displayAtIndex: displayAtIndex,
          spaceAtIndex: spaceAtIndex,
          displayOrdered: displayOrdered,
          spaceOrdered: spaceOrdered,
          displayPosition: displayPosition,
          spaceMouse: spaceMouse,
          windowMouse: windowMouse,
        ), status: status,
      )
      source.setEventHandler {
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { return }

        try? Self.handle(client, handlers: handlers, operations: operations)
      }
      source.setCancelHandler {
        close(descriptor)
        unlink(endpoint.socket.path)
        close(lock)
      }
      self.source = source
      self.operations = operations
      source.activate()
    }

    private static func listen(at endpoint: Endpoint) throws -> (lock: Int32, descriptor: Int32) {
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
        guard chmod(endpoint.socket.path, 0o600) == 0, Darwin.listen(descriptor, 8) == 0 else {
          throw Failure.transportError
        }
      } catch {
        close(descriptor)
        if bound { unlink(endpoint.socket.path) }
        close(lock)
        throw error
      }

      return (lock, descriptor)
    }

    deinit { stop() }

    public func stop() {
      operations.stop()
      source.cancel()
    }

    private static func handle(_ client: Int32, handlers: ServerHandlers, operations: Operations) throws {
      var handedOff = false
      defer { if !handedOff { close(client) } }
      try Socket.configure(client)
      try Socket.verifyPeer(client)
      let deadline = DispatchTime.now() + .seconds(2)
      let bytes = try Socket.receive(client, deadline: deadline)
      let request = (try? JSONDecoder().decode(Request.self, from: bytes))
        ?? Request.recoverEnvelope(from: bytes)
      if let request, request.protocolVersion == protocolVersion, let method = Method(rawValue: request.method) {
        do throws(Failure) {
          if let execute = try handlers.execution(for: request, method: method, bytes: bytes) {
            let run = try operations.start(
              request, method: method, replyClient: method.isDetached ? nil : client, execute: execute,
            )
            handedOff = !method.isDetached
            if handedOff { return }
            // Acceptance is committed before replying and survives a lost reply.
            try? Socket.send(Response(requestID: request.requestID, run: run), to: client, deadline: deadline)
            return
          }
        } catch {
          try Socket.send(Response.failed(error, requestID: request.requestID), to: client, deadline: deadline)
          return
        }
        if method.isRunLookup, let runID = request.runID {
          let response = if let run = operations.lookup(runID, cancel: method == .runCancel) {
            Response(requestID: request.requestID, run: run)
          } else {
            Response.failed(.runNotFound, requestID: request.requestID)
          }
          try Socket.send(response, to: client, deadline: deadline)
          return
        }
      }
      let supportsCommands = if case .some = handlers.runCommand { true } else { false }
      let response = answer(
        request, status: handlers.status, workflowList: handlers.workflowList,
        supportsCommands: supportsCommands,
      )
      let limit = response.workflowList == nil ? Method.status.responseLimit : Method.workflowList.responseLimit
      try send(response, to: client, deadline: deadline, limit: limit)
    }

    static func send(_ response: Response, to client: Int32, deadline: DispatchTime, limit: Int) throws {
      do {
        try Socket.send(response, to: client, deadline: deadline, limit: limit)
      } catch Failure.responseTooLarge {
        try Socket.send(
          Response.failed(.responseTooLarge, requestID: response.requestID),
          to: client,
          deadline: deadline,
        )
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
