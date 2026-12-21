import Darwin
import Foundation
import os

extension ServiceIPC {
  enum ExecutionResult {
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

  final class Operations: Sendable {
    typealias Schedule = @Sendable (@escaping @Sendable () async -> Void) -> Task<Void, Never>

    private enum RunKey: Hashable {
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
      var active: [RunKey: Active] = [:]
      var completed: [Completed] = []
      var reservedRunIDs: Set<UUID> = []

      mutating func reserve(_ runID: UUID, method: Method) -> Failure? {
        let id = RunKey.run(runID)
        expireCompleted()
        guard active[id] == nil, !reservedRunIDs.contains(runID),
              !completed.contains(where: { $0.run.id == runID })
        else { return .runIDAlreadyExists }
        guard active.values.count(where: { $0.run != nil }) < Operations.activeRunLimit
        else { return .runCapacityReached }

        if method.reservesRunID {
          guard reservedRunIDs.count < Operations.reservedRunIDLimit else { return .runIDCapacityReached }

          reservedRunIDs.insert(runID)
        }
        return nil
      }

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
      _ request: Request, method: Method, replyClient: Int32?, execute: @escaping Server.Execution,
    ) throws(Failure) -> Run? {
      let result: Result<Run?, Failure> = state.withLock { state in
        guard !state.stopped else { return .failure(.unavailable) }

        let run: Run?
        let id: RunKey
        if method.isInventoryQuery {
          run = nil
          id = .inventoryQuery(UUID())
        } else {
          id = .run(request.requestID)
          if let failure = state.reserve(request.requestID, method: method) { return .failure(failure) }
          run = Run(id: request.requestID, state: .running)
        }

        let task = schedule { [weak self] in
          guard let claim = self?.claim(id) else { return }

          let result: Result<ExecutionResult, Failure>
          do throws(Failure) {
            guard claim == .ready, !Task.isCancelled else { throw .runCancelled }

            result = try await .success(execute())
          } catch {
            result = .failure(error)
          }
          guard let client = self?.complete(id, result: result) else { return }

          defer { close(client) }
          let response: Response = switch result {
          case let .success(value): value.response(requestID: request.requestID, method: method)
          case let .failure(error): .failed(error, requestID: request.requestID)
          }
          try? Server.send(
            response,
            to: client,
            deadline: DispatchTime.now() + .seconds(2),
            limit: method.responseLimit,
          )
        }
        state.active[id] = Active(task: task, replyClient: replyClient, run: run)
        return .success(run)
      }
      return try result.get()
    }

    func lookup(_ runID: UUID, cancel: Bool) -> Run? {
      let (run, task): (Run?, Task<Void, Never>?) = state.withLock { state in
        state.expireCompleted()
        let id = RunKey.run(runID)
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

    private func claim(_ id: RunKey) -> Claim? {
      state.withLock { state in
        // Registration and shutdown share this lock. A worker that loses to stop never invokes the host.
        guard !state.stopped, let active = state.active[id], !active.claimed else { return nil }

        state.active[id]?.claimed = true
        return active.run?.state == .cancellationRequested ? .cancellationRequested : .ready
      }
    }

    private func complete(_ id: RunKey, result: Result<ExecutionResult, Failure>) -> Int32? {
      state.withLock { state in
        guard let active = state.active.removeValue(forKey: id) else { return nil }

        if case let .run(runID) = id {
          let run = switch result {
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
}
