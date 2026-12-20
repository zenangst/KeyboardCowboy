import Darwin
import Dispatch
import Foundation
import os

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
    internal typealias Execution = @Sendable () async throws(Failure) -> ExecutionResult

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
      let operations = Operations()
      source.setEventHandler {
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { return }

        try? Self.handle(
          client, status: status, workflowList: workflowList, runWorkflow: runWorkflow,
          runEditorWorkflow: runEditorWorkflow, runCommand: runCommand,
          listWindows: listWindows, listDisplays: listDisplays, listSpaces: listSpaces, queryDisplay: queryDisplay,
          querySpaces: querySpaces, queryWindows: queryWindows, queryWindowDetails: queryWindowDetails,
          queryDisplayOwner: queryDisplayOwner, querySpacesForWindow: querySpacesForWindow,
          projectInventory: projectInventory, currentDisplay: currentDisplay, currentSpace: currentSpace,
          currentWindow: currentWindow, displayAtIndex: displayAtIndex, spaceAtIndex: spaceAtIndex,
          displayOrdered: displayOrdered, spaceOrdered: spaceOrdered,
          displayPosition: displayPosition, spaceMouse: spaceMouse, windowMouse: windowMouse, operations: operations,
        )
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

    deinit { stop() }

    public func stop() {
      operations.stop()
      source.cancel()
    }

    private static func handle(
      _ client: Int32, status: () -> Status, workflowList: () -> WorkflowList?, runWorkflow: RunWorkflow?,
      runEditorWorkflow: RunEditorWorkflow?, runCommand: RunCommand?,
      listWindows: ListWindows?, listDisplays: ListDisplays?, listSpaces: ListSpaces?,
      queryDisplay: QueryDisplay?, querySpaces: QuerySpaces?, queryWindows: QueryWindows?,
      queryWindowDetails: QueryWindowDetails?, queryDisplayOwner: QueryDisplayOwner?,
      querySpacesForWindow: QuerySpacesForWindow?, projectInventory: ProjectInventory?,
      currentDisplay: ListDisplays?, currentSpace: ListSpaces?,
      currentWindow: (@Sendable () async throws(Failure) -> WindowList)?,
      displayAtIndex: (@Sendable (UInt32) async throws(Failure) -> DisplayList)?,
      spaceAtIndex: (@Sendable (UInt32) async throws(Failure) -> SpaceList)?,
      displayOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> DisplayList)?,
      spaceOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> SpaceList)?,
      displayPosition: (@Sendable (DisplayPosition) async throws(Failure) -> DisplayList)?,
      spaceMouse: ListSpaces?, windowMouse: (@Sendable () async throws(Failure) -> WindowList)?,
      operations: Operations,
    ) throws {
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
          var windowFields: [WindowField]?
          var selector: String?
          if method != .inventoryProject {
            // Codable ignores unknown keys and treats null as missing. Require the exact request fields.
            var expectedKeys: Set = ["protocolVersion", "requestID", "method"]
            // Leave required values and unsupported-method precedence to execution(for:).
            switch method {
            case .commandRun, .commandRunTracked, .commandRunInApp, .commandRunInAppTracked,
                 .commandRunWithOutput, .commandRunWithOutputTracked, .commandRunDetached:
              if request.commandID != nil { expectedKeys.insert("commandID") }
              if request.commandArgument != nil { expectedKeys.insert("commandArgument") }
              if request.applicationBundleID != nil { expectedKeys.insert("applicationBundleID") }
            case .workflowRun, .workflowRunTracked, .workflowRunDetached, .editorWorkflowRun:
              if request.workflowID != nil { expectedKeys.insert("workflowID") }
              if request.configurationDigest != nil { expectedKeys.insert("configurationDigest") }
            case .runStatus, .runCancel: expectedKeys.insert("runID")
            case .windowList: expectedKeys.insert("windowScope")
            default: break
            }
            if let selectorID = method.selectorIDField { expectedKeys.insert(selectorID) }
            if method.isIndexQuery { expectedKeys.insert("index") }
            let hasSelector = method.isOrderedQuery || method == .displayPosition
            if hasSelector { expectedKeys.insert("selector") }
            if method == .windowDetails { expectedKeys.insert("fields") }
            guard let fields = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
                  Set(fields.keys) == expectedKeys else { throw .invalidRequest }

            if hasSelector { selector = fields["selector"] as? String }
            if method == .windowDetails {
              guard let names = fields["fields"] as? [String] else { throw .invalidRequest }

              let selection = names.compactMap(WindowField.init(rawValue:))
              guard selection.count == names.count, WindowField.isValidSelection(selection)
              else { throw .invalidRequest }

              windowFields = selection
            }
          }
          let projection = method == .inventoryProject ? try InventoryProjectionRequest.validated(from: bytes) : nil
          if let execute = try execution(
            for: request, method: method, runWorkflow: runWorkflow, runEditorWorkflow: runEditorWorkflow,
            runCommand: runCommand, listWindows: listWindows,
            listDisplays: listDisplays, listSpaces: listSpaces, queryDisplay: queryDisplay, querySpaces: querySpaces,
            queryWindows: queryWindows, queryWindowDetails: queryWindowDetails, queryDisplayOwner: queryDisplayOwner,
            querySpacesForWindow: querySpacesForWindow, windowFields: windowFields,
            projection: projection, projectInventory: projectInventory, currentDisplay: currentDisplay,
            currentSpace: currentSpace, currentWindow: currentWindow,
            displayAtIndex: displayAtIndex, spaceAtIndex: spaceAtIndex,
            selector: selector, displayOrdered: displayOrdered, spaceOrdered: spaceOrdered,
            displayPosition: displayPosition, spaceMouse: spaceMouse, windowMouse: windowMouse,
          ) {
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
      let supportsCommands = if case .some = runCommand { true } else { false }
      let response = answer(request, status: status, workflowList: workflowList, supportsCommands: supportsCommands)
      let limit = response.workflowList == nil ? Method.status.responseLimit : Method.workflowList.responseLimit
      try send(response, to: client, deadline: deadline, limit: limit)
    }

    private static func send(_ response: Response, to client: Int32, deadline: DispatchTime, limit: Int) throws {
      do {
        try Socket.send(response, to: client, deadline: deadline, limit: limit)
      } catch Failure.responseTooLarge {
        try Socket.send(
          Response.failed(.responseTooLarge, requestID: response.requestID),
          to: client,
          deadline: deadline
        )
      }
    }

    private static func execution(
      for request: Request, method: Method, runWorkflow: RunWorkflow?, runEditorWorkflow: RunEditorWorkflow?,
      runCommand: RunCommand?, listWindows: ListWindows?,
      listDisplays: ListDisplays?, listSpaces: ListSpaces?, queryDisplay: QueryDisplay?,
      querySpaces: QuerySpaces?, queryWindows: QueryWindows?, queryWindowDetails: QueryWindowDetails?,
      queryDisplayOwner: QueryDisplayOwner?, querySpacesForWindow: QuerySpacesForWindow?, windowFields: [WindowField]?,
      projection: InventoryProjectionRequest?, projectInventory: ProjectInventory?,
      currentDisplay: ListDisplays?, currentSpace: ListSpaces?,
      currentWindow: (@Sendable () async throws(Failure) -> WindowList)?,
      displayAtIndex: (@Sendable (UInt32) async throws(Failure) -> DisplayList)?,
      spaceAtIndex: (@Sendable (UInt32) async throws(Failure) -> SpaceList)?,
      selector: String?,
      displayOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> DisplayList)?,
      spaceOrdered: (@Sendable (OrderedSelector) async throws(Failure) -> SpaceList)?,
      displayPosition: (@Sendable (DisplayPosition) async throws(Failure) -> DisplayList)?,
      spaceMouse: ListSpaces?, windowMouse: (@Sendable () async throws(Failure) -> WindowList)?,
    ) throws(Failure) -> Execution? {
      guard method == .windowList || request.windowScope == nil else { throw .invalidRequest }
      guard method.isRunLookup == (request.runID != nil) else { throw .invalidRequest }
      guard method.requiresApplicationBundleID || method == .commandRunDetached || request.applicationBundleID == nil
      else { throw .invalidRequest }
      guard method
        .selectorIDField != nil || (request.displayID == nil && request.spaceID == nil && request.windowID == nil)
      else { throw .invalidRequest }
      guard method.isIndexQuery || request.index == nil else { throw .invalidRequest }
      guard method == .editorWorkflowRun || request.configurationDigest == nil else { throw .invalidRequest }

      switch method {
      case .editorWorkflowRun:
        guard let runEditorWorkflow else { throw .unsupportedMethod }
        guard let id = request.workflowID, !id.isEmpty, let digest = request.configurationDigest, digest.count == 32,
              request.commandID == nil, request.commandArgument == nil else { throw .invalidRequest }

        return { () async throws(Failure) in try await .workflow(runEditorWorkflow(id, digest)) }
      case .workflowRun, .workflowRunTracked, .workflowRunDetached:
        guard let runWorkflow else { throw .unsupportedMethod }
        guard let id = request.workflowID, !id.isEmpty, request.commandID == nil, request.commandArgument == nil
        else { throw .invalidRequest }

        return { () async throws(Failure) in .workflow(try await runWorkflow(id)) }
      case .commandRun, .commandRunInApp, .commandRunWithOutput, .commandRunTracked, .commandRunInAppTracked,
           .commandRunWithOutputTracked, .commandRunDetached:
        guard let runCommand else { throw .unsupportedMethod }
        guard let id = request.commandID, !id.isEmpty, request.workflowID == nil else { throw .invalidRequest }
        guard let command = CommandID(rawValue: id) else { throw .commandNotFound }

        let argument = request.commandArgument
        guard command.acceptsArgument(argument),
              argument.map({ !$0.isEmpty && $0.utf8.count <= 2048 && !$0.utf8.contains(0) }) ?? true
        else { throw .invalidRequest }

        let bundleID = request.applicationBundleID
        let includeOutput = method.includesCommandOutput
        guard !includeOutput || command == .runShortcut else { throw .invalidRequest }

        if method.requiresApplicationBundleID || bundleID != nil {
          guard command.supportsApplicationBundleID, let bundleID, !bundleID.isEmpty,
                bundleID.utf8.count <= 255, !bundleID.utf8.contains(0) else { throw .invalidRequest }
        }

        return { () async throws(Failure) in
          .command(try await runCommand(command, argument, bundleID, includeOutput)) }
      case .windowList:
        guard let listWindows else { throw .unsupportedMethod }
        guard let scope = request.windowScope, request.workflowID == nil,
              request.commandID == nil, request.commandArgument == nil else { throw .invalidRequest }

        return { () async throws(Failure) in .windowList(try await listWindows(scope)) }
      case .displayGet:
        guard let id = request.displayID, id != 0 else { throw .invalidRequest }
        guard let queryDisplay else { throw .unsupportedMethod }

        return { () async throws(Failure) in .displayList(try await queryDisplay(id)) }
      case .displayListOnSpace, .displayListOnWindow:
        let selector: DisplayOwnerSelector
        switch (request.spaceID, request.windowID) {
        case let (id?, nil) where id != 0: selector = .space(id)
        case let (nil, id?) where id != 0: selector = .window(id)
        default: throw .invalidRequest
        }
        guard let queryDisplayOwner else { throw .unsupportedMethod }

        return { () async throws(Failure) in .displayList(try await queryDisplayOwner(selector)) }
      case .spaceGet, .spaceListOnDisplay:
        let selector: SpaceSelector
        switch (request.spaceID, request.displayID) {
        case let (id?, nil) where id != 0: selector = .id(id)
        case let (nil, id?) where id != 0: selector = .display(id)
        default: throw .invalidRequest
        }
        guard let querySpaces else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .spaceList(querySpaces(selector)) }
      case .spaceListForWindow:
        guard let id = request.windowID, id != 0 else { throw .invalidRequest }
        guard let querySpacesForWindow else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .spaceList(querySpacesForWindow(id)) }
      case .windowGet, .windowListOnDisplay, .windowListOnSpace:
        let selector: WindowSelector
        switch (request.windowID, request.displayID, request.spaceID) {
        case let (id?, nil, nil) where id != 0: selector = .id(id)
        case let (nil, id?, nil) where id != 0: selector = .display(id)
        case let (nil, nil, id?) where id != 0: selector = .space(id)
        default: throw .invalidRequest
        }
        guard let queryWindows else { throw .unsupportedMethod }

        return { () async throws(Failure) in try await .windowList(queryWindows(selector)) }
      case .windowDetails:
        guard let id = request.windowID, id != 0, let fields = windowFields else { throw .invalidRequest }
        guard let queryWindowDetails else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let details = try await queryWindowDetails(id, fields)
          guard details.matches(id, requestedFields: fields) else { throw .invalidResponse }

          return .windowDetails(details)
        }
      case .inventoryProject:
        guard let projection else { throw .invalidRequest }
        guard let projectInventory else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let result = try await projectInventory(projection.query, projection.fields)
          guard result.matches(projection.query, fields: projection.fields) else { throw .invalidResponse }

          return .inventoryProjection(result)
        }
      case .displayCurrent:
        guard let currentDisplay else { throw .unsupportedMethod }

        return { () async throws(Failure) in .displayList(try await currentDisplay()) }
      case .spaceCurrent:
        guard let currentSpace else { throw .unsupportedMethod }

        return { () async throws(Failure) in .spaceList(try await currentSpace()) }
      case .windowCurrent:
        guard let currentWindow else { throw .unsupportedMethod }

        return { () async throws(Failure) in .windowList(try await currentWindow()) }
      case .displayAtIndex:
        guard let index = request.index, index > 0 else { throw .invalidRequest }
        guard let displayAtIndex else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let displays = try await displayAtIndex(index)
          guard displays.isValidSingleResult else { throw .invalidResponse }

          return .displayList(displays)
        }
      case .spaceAtIndex:
        guard let index = request.index, index > 0 else { throw .invalidRequest }
        guard let spaceAtIndex else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let spaces = try await spaceAtIndex(index)
          guard spaces.isValidSingleResult else { throw .invalidResponse }

          return .spaceList(spaces)
        }
      case .displayOrdered:
        guard let selector, let orderedSelector = OrderedSelector(rawValue: selector) else { throw .invalidRequest }
        guard let displayOrdered else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let displays = try await displayOrdered(orderedSelector)
          guard displays.isValidSingleResult else { throw .invalidResponse }

          return .displayList(displays)
        }
      case .spaceOrdered:
        guard let selector, let orderedSelector = OrderedSelector(rawValue: selector) else { throw .invalidRequest }
        guard let spaceOrdered else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let spaces = try await spaceOrdered(orderedSelector)
          guard spaces.isValidSingleResult else { throw .invalidResponse }

          return .spaceList(spaces)
        }
      case .displayPosition:
        guard let selector, let position = DisplayPosition(rawValue: selector) else { throw .invalidRequest }
        guard let displayPosition else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let displays = try await displayPosition(position)
          guard displays.isValidSingleResult else { throw .invalidResponse }

          return .displayList(displays)
        }
      case .spaceMouse:
        guard let spaceMouse else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let spaces = try await spaceMouse()
          guard spaces.isValidSingleResult else { throw .invalidResponse }

          return .spaceList(spaces)
        }
      case .windowMouse:
        guard let windowMouse else { throw .unsupportedMethod }

        return { () async throws(Failure) in
          let windows = try await windowMouse()
          guard windows.isValidPointerResult else { throw .invalidResponse }

          return .windowList(windows)
        }
      case .displayList, .spaceList, .status, .workflowList, .commandList, .runStatus, .runCancel:
        guard request.workflowID == nil, request.commandID == nil, request.commandArgument == nil
        else { throw .invalidRequest }

        switch method {
        case .displayList:
          guard let listDisplays else { throw .unsupportedMethod }

          return { () async throws(Failure) in .displayList(try await listDisplays()) }
        case .spaceList:
          guard let listSpaces else { throw .unsupportedMethod }

          return { () async throws(Failure) in .spaceList(try await listSpaces()) }
        default:
          return nil
        }
      }
    }

    internal enum ExecutionResult {
      case workflow(RunOutcome)
      case command(CommandResult)
      case windowList(WindowList)
      case windowDetails(WindowDetails)
      case displayList(DisplayList)
      case spaceList(SpaceList)
      case inventoryProjection(InventoryProjection)

      var runState: Run.State? {
        let outcome: RunOutcome
        switch self {
        case let .workflow(value): outcome = value
        case let .command(result): outcome = result.outcome
        case .windowList, .windowDetails, .displayList, .spaceList, .inventoryProjection: return nil
        }
        return outcome == .succeeded ? .succeeded : .noOp
      }

      func response(requestID: UUID, method: Method) -> Response {
        switch self {
        case let .workflow(outcome):
          return Response(requestID: requestID, workflowRun: outcome)
        case let .command(result):
          var output: String?
          if method.includesCommandOutput, result.outcome == .succeeded {
            guard let text = result.output else { return .failed(.shortcutOutputUnavailable, requestID: requestID) }
            guard text.utf8.count <= method.responseLimit
            else { return .failed(.responseTooLarge, requestID: requestID) }

            output = text
          }
          return Response(requestID: requestID, commandRun: result.outcome, commandOutput: output)
        case let .windowList(list):
          return Response(requestID: requestID, windowList: list)
        case let .windowDetails(details):
          return Response(requestID: requestID, windowDetails: details)
        case let .displayList(list):
          return Response(requestID: requestID, displayList: list)
        case let .spaceList(list):
          return Response(requestID: requestID, spaceList: list)
        case let .inventoryProjection(projection):
          return Response(requestID: requestID, inventoryProjection: projection)
        }
      }
    }

    internal final class Operations: Sendable {
      typealias Schedule = @Sendable (@escaping @Sendable () async -> Void) -> Task<Void, Never>

      private enum ID: Hashable {
        case run(UUID)
        case inventoryQuery(UUID)
      }

      private enum Claim {
        case ready, cancellationRequested
      }

      private struct Active {
        let task: Task<Void, Never>
        let replyClient: Int32?
        var run: Run?
        var claimed = false
      }

      private struct Completed {
        let run: Run
        let expiration: ContinuousClock.Instant
      }

      private struct State {
        var stopped = false
        var active: [ID: Active] = [:]
        var completed: [Completed] = []
        var reservedRunIDs: Set<UUID> = []

        mutating func expireCompleted() {
          let now = ContinuousClock.now
          completed.removeAll { $0.expiration <= now }
        }
      }

      private let state = OSAllocatedUnfairLock(initialState: State())
      private let schedule: Schedule
      private static let activeRunLimit = 64
      private static let completedRunLimit = 256
      private static let completedRunTTL: Duration = .seconds(15 * 60)
      static let reservedRunIDLimit = 4096

      init(schedule: @escaping Schedule = { operation in Task(operation: operation) }) {
        self.schedule = schedule
      }

      func start(
        _ request: Request, method: Method, replyClient: Int32?, execute: @escaping Execution,
      ) throws(Failure) -> Run? {
        let result: Result<Run?, Failure> = state.withLock { state in
          guard !state.stopped else { return .failure(.unavailable) }

          let run: Run?
          let id: ID
          if method.isInventoryQuery {
            run = nil
            id = .inventoryQuery(UUID())
          } else {
            id = .run(request.requestID)
            state.expireCompleted()
            guard state.active[id] == nil, !state.reservedRunIDs.contains(request.requestID),
                  !state.completed.contains(where: { $0.run.id == request.requestID })
            else { return .failure(.runIDAlreadyExists) }
            guard state.active.values.count(where: { $0.run != nil }) < Self.activeRunLimit
            else { return .failure(.runCapacityReached) }

            if method.reservesRunID {
              guard state.reservedRunIDs.count < Self.reservedRunIDLimit else { return .failure(.runIDCapacityReached) }

              state.reservedRunIDs.insert(request.requestID)
            }
            run = Run(id: request.requestID, state: .running)
          }

          let task = schedule { [weak self] in
            guard let claim = self?.claim(id) else { return }

            let result: Result<ExecutionResult, Failure>
            do throws(Failure) {
              guard claim == .ready, !Task.isCancelled else { throw .runCancelled }

              result = .success(try await execute())
            } catch {
              result = .failure(error)
            }
            guard let client = self?.complete(id, result: result) else { return }

            defer { close(client) }
            let response: Response = switch result {
            case let .success(value): value.response(requestID: request.requestID, method: method)
            case let .failure(error): .failed(error, requestID: request.requestID)
            }
            try? send(response, to: client, deadline: DispatchTime.now() + .seconds(2), limit: method.responseLimit)
          }
          state.active[id] = Active(task: task, replyClient: replyClient, run: run)
          return .success(run)
        }
        return try result.get()
      }

      func lookup(_ runID: UUID, cancel: Bool) -> Run? {
        let (run, task): (Run?, Task<Void, Never>?) = state.withLock { state in
          state.expireCompleted()
          let id = ID.run(runID)
          guard let run = state.active[id]?.run else {
            return (state.completed.first { $0.run.id == runID }?.run, nil)
          }
          guard cancel, run.state == .running else { return (run, nil) }

          let update = Run(id: runID, state: .cancellationRequested)
          state.active[id]?.run = update
          return (update, state.active[id]?.task)
        }
        task?.cancel()
        return run
      }

      func stop() {
        let active = state.withLock { state in
          state.stopped = true
          let active = state.active
          state.active.removeAll()
          state.completed.removeAll()
          state.reservedRunIDs.removeAll()
          return active
        }
        for operation in active.values { operation.task.cancel() }
        for operation in active.values {
          if let client = operation.replyClient { close(client) }
        }
      }

      private func claim(_ id: ID) -> Claim? {
        state.withLock { state in
          // Registration and shutdown share this lock. A worker that loses to stop never invokes the host.
          guard !state.stopped, let active = state.active[id], !active.claimed else { return nil }

          state.active[id]?.claimed = true
          return active.run?.state == .cancellationRequested ? .cancellationRequested : .ready
        }
      }

      private func complete(_ id: ID, result: Result<ExecutionResult, Failure>) -> Int32? {
        state.withLock { state in
          guard let active = state.active.removeValue(forKey: id) else { return nil }

          if case let .run(runID) = id {
            let run: Run = switch result {
            case let .success(value):
              if let runState = value.runState {
                Run(id: runID, state: runState)
              } else {
                Run(id: runID, state: .failed, error: .transportError)
              }
            case let .failure(error):
              Run(id: runID, state: error == .runCancelled ? .cancelled : .failed, error: error)
            }
            state.expireCompleted()
            let expiration = ContinuousClock.now.advanced(by: Self.completedRunTTL)
            state.completed.append(Completed(run: run, expiration: expiration))
            if state.completed.count > Self.completedRunLimit { state.completed.removeFirst() }
          }
          return active.replyClient
        }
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
