import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test(.timeLimit(.minutes(1))) func `stopping cancels work and closes pending blocking replies`() async throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let (started, signalStarted) = AsyncStream<Void>.makeStream()
  let (cancelled, signalCancelled) = AsyncStream<Void>.makeStream()
  let (release, releaseRun) = AsyncStream<Void>.makeStream()
  defer { releaseRun.finish() }
  let gate = Task.detached { for await _ in release {} }
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { _ in
    await withTaskCancellationHandler {
      signalStarted.finish()
      await gate.value
    } onCancel: {
      signalCancelled.finish()
    }
    return .succeeded
  }, status: runTestStatus)
  defer { server.stop() }

  let blocking = Task.detached { try ServiceIPC.runWorkflow("workflow", at: endpoint) }
  for await _ in started {}
  server.stop()
  for await _ in cancelled {}
  await #expect(throws: ServiceIPC.Failure.workflowOutcomeUnknown) { try await blocking.value }
}

@Test(.timeLimit(.minutes(1))) func `stopping before execution is claimed prevents host invocation`() async throws {
  var descriptors: [Int32] = [-1, -1]
  try #require(pipe(&descriptors) == 0)
  let reader = descriptors[0]
  let writer = descriptors[1]
  var handedOff = false
  defer {
    close(reader)
    if !handedOff { close(writer) }
  }
  try #require(fcntl(reader, F_SETFL, O_NONBLOCK) == 0)

  let (scheduled, signalScheduled) = AsyncStream<Void>.makeStream()
  let (release, releaseWorker) = AsyncStream<Void>.makeStream()
  defer { releaseWorker.finish() }
  let gate = Task.detached { for await _ in release {} }
  let worker = OSAllocatedUnfairLock(initialState: Task<Void, Never>?.none)
  let operations = ServiceIPC.Server.Operations { execute in
    let task = Task {
      await withTaskCancellationHandler {
        signalScheduled.finish()
        await gate.value
        await execute()
      } onCancel: {
        #expect(fcntl(writer, F_GETFD) >= 0)
      }
    }
    worker.withLock { $0 = task }
    return task
  }
  let method = ServiceIPC.Method.workflowRunTracked
  let id = UUID()
  let request = ServiceIPC.Request(
    protocolVersion: ServiceIPC.protocolVersion, requestID: id, method: method.rawValue, workflowID: "workflow",
  )
  let accepted = try operations.start(request, method: method, replyClient: writer) {
    Issue.record("A worker claimed after stop invoked the host")
    return .workflow(.succeeded)
  }
  handedOff = true
  defer { operations.stop() }
  #expect(accepted == .init(id: id, state: .running))
  let task = try #require(worker.withLock { $0 })
  for await _ in scheduled {}
  operations.stop()
  #expect(task.isCancelled)
  expectPendingReplyClosed(reader)
  releaseWorker.finish()
  await task.value
}

private func expectPendingReplyClosed(_ reader: Int32) {
  // A concurrent process launch can briefly retain a copy of the writer.
  let deadline = ContinuousClock.now + .seconds(2)
  var pipeState = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
  var byte: UInt8 = 0
  while true {
    let remaining = ContinuousClock.now.duration(to: deadline)
    guard remaining > .zero else {
      Issue.record("Timed out waiting for EOF on the pending reply")
      break
    }

    let ready = poll(&pipeState, 1, Int32(remaining / .milliseconds(1)) + 1)
    if ready < 0, errno == EINTR { continue }
    guard ready > 0 else {
      Issue.record(ready == 0 ? "Timed out waiting for EOF on the pending reply" : "poll failed: errno \(errno)")
      break
    }

    let count = read(reader, &byte, 1)
    let readError = count < 0 ? errno : 0
    if readError == EINTR { continue }
    #expect(count == 0, "Expected EOF on the pending reply (read errno: \(readError))")
    break
  }
}

@Test(.timeLimit(.minutes(1)))
@MainActor
func `completed history evicts status but preserves active runs and reserved IDs`() async throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let (release, releaseRun) = AsyncStream<Void>.makeStream()
  defer { releaseRun.finish() }
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { name in
    if name == "active" {
      for await _ in release {}
    }
    return .succeeded
  }, status: runTestStatus)
  defer { server.stop() }

  let activeID = UUID()
  let trackedID = UUID()
  let detachedID = UUID()
  let legacyID = UUID()
  #expect(try ServiceIPC.runWorkflow("active", detach: true, requestID: activeID, at: endpoint).run?.state == .running)
  #expect(try ServiceIPC.runWorkflow("completed", requestID: trackedID, at: endpoint).workflowRun == .succeeded)
  #expect(try ServiceIPC.runWorkflow(
    "completed", detach: true, requestID: detachedID, requireTracking: false, at: endpoint,
  )
  .run?
  .state == .running)
  _ = try await waitForRun(detachedID, state: .succeeded, at: endpoint)
  #expect(try ServiceIPC.runWorkflow(
    "completed", requestID: legacyID, requireTracking: false, at: endpoint,
  )
  .workflowRun == .succeeded)
  for _ in 0 ..< 256 {
    let reply = try ServiceIPC.runWorkflow("completed", at: endpoint)
    try #require(reply.workflowRun == .succeeded)
  }

  #expect(try ServiceIPC.runStatus(activeID, at: endpoint).run?.state == .running)
  for id in [trackedID, detachedID] {
    #expect(try ServiceIPC.runStatus(id, at: endpoint).error == .runNotFound)
    #expect(try ServiceIPC.runWorkflow("completed", requestID: id, at: endpoint).error == .runIDAlreadyExists)
    #expect(try ServiceIPC.runWorkflow(
      "completed", requestID: id, requireTracking: false, at: endpoint,
    )
    .error == .runIDAlreadyExists)
    #expect(try ServiceIPC.cancelRun(id, at: endpoint).error == .runNotFound)
  }
  #expect(try ServiceIPC.runStatus(legacyID, at: endpoint).error == .runNotFound)
  #expect(try ServiceIPC.runWorkflow(
    "completed", requestID: legacyID, requireTracking: false, at: endpoint,
  )
  .workflowRun == .succeeded)
}

@Test(.timeLimit(.minutes(1)))
@MainActor
func `exhausting run ID reservations fails closed without blocking legacy runs`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { _ in .succeeded }, status: runTestStatus)
  defer { server.stop() }

  let firstID = UUID()
  #expect(try ServiceIPC.runWorkflow("workflow", requestID: firstID, at: endpoint).workflowRun == .succeeded)
  for _ in 1 ..< ServiceIPC.Server.Operations.reservedRunIDLimit {
    let reply = try ServiceIPC.runWorkflow("workflow", requestID: UUID(), at: endpoint)
    try #require(reply.workflowRun == .succeeded)
  }
  #expect(try ServiceIPC.runWorkflow("workflow", requestID: UUID(), at: endpoint).error == .runIDCapacityReached)
  #expect(try ServiceIPC.runWorkflow(
    "workflow", detach: true, requestID: UUID(), at: endpoint,
  )
  .error == .runIDCapacityReached)
  #expect(try ServiceIPC.runWorkflow("workflow", requestID: firstID, at: endpoint).error == .runIDAlreadyExists)
  #expect(try ServiceIPC.runWorkflow("workflow", at: endpoint).workflowRun == .succeeded)
}
