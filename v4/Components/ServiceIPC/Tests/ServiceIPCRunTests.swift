import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test func trackingAndDetachmentRequireACallerSuppliedIDBeforeConnecting() {
  let endpoint = temporaryEndpoint()
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runWorkflow("workflow", requireTracking: true, at: endpoint)
  }
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runWorkflow("workflow", detach: true, requireTracking: false, at: endpoint)
  }
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runCommand("window.fill", requireTracking: true, at: endpoint)
  }
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runCommand("window.fill", detach: true, at: endpoint)
  }
}

@Test @MainActor func olderServiceRejectsTrackedBlockingMethodsBeforeExecution() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let methods = OSAllocatedUnfairLock(initialState: [String]())
  let effects = OSAllocatedUnfairLock(initialState: 0)
  let server = try testPeer(at: endpoint) { request in
    methods.withLock { $0.append(request.method) }
    switch request.method {
    case "workflow.run":
      effects.withLock { $0 += 1 }
      return .init(requestID: request.requestID, workflowRun: .succeeded)
    case "command.run", "command.run-in-app", "command.run-with-output":
      effects.withLock { $0 += 1 }
      let output = request.method == "command.run-with-output" ? "stdout" : nil
      return .init(requestID: request.requestID, commandRun: .succeeded, commandOutput: output)
    default:
      return .failed(.unsupportedMethod, requestID: request.requestID)
    }
  }
  defer { server.cancel() }

  let id = UUID()
  #expect(throws: ServiceIPC.Failure.unsupportedMethod) {
    try ServiceIPC.runEditorWorkflow("workflow", configurationDigest: Data(repeating: 0, count: 32), at: endpoint)
  }
  #expect(try ServiceIPC.runWorkflow("workflow", requestID: id, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.runCommand("window.fill", requestID: id, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.runCommand(
    "open.url", argument: "https://example.com", applicationBundleID: "com.example.fixture", requestID: id,
    at: endpoint,
  )
  .error == .unsupportedMethod)
  #expect(try ServiceIPC.runCommand(
    "shortcut.run", argument: "shortcut", includeOutput: true, requestID: id, at: endpoint,
  )
  .error == .unsupportedMethod)
  #expect(effects.withLock { $0 } == 0)

  let legacy = try ServiceIPC.runWorkflow("workflow", requestID: id, requireTracking: false, at: endpoint)
  #expect(legacy.workflowRun == .succeeded)
  #expect(legacy.requestID == id)
  #expect(try ServiceIPC.runCommand("window.fill", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand(
    "open.url", argument: "https://example.com", applicationBundleID: "com.example.fixture",
    requestID: id, requireTracking: false, at: endpoint,
  )
  .commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand(
    "shortcut.run", argument: "shortcut", includeOutput: true, at: endpoint,
  )
  .commandOutput == "stdout")
  #expect(effects.withLock { $0 } == 4)
  #expect(methods.withLock { $0 } == [
    "workflow.run-from-editor",
    "workflow.run-tracked", "command.run-tracked", "command.run-in-app-tracked", "command.run-with-output-tracked",
    "workflow.run", "command.run", "command.run-in-app", "command.run-with-output",
  ])
}

@Test func `editor run sends the digest and returns the outcome or failure`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let digest = Data(repeating: 1, count: 32)
  let server = try ServiceIPC.Server(at: endpoint, runEditorWorkflow: { id, received async throws(ServiceIPC.Failure) in
    guard received == digest else { throw .configurationMismatch }

    switch id {
    case "open": return .succeeded
    case "empty": return .noOp
    default: throw .activationReviewRequired
    }
  }, status: { .init(serviceVersion: "test", configuration: .loaded, hasSnapshot: true) })
  defer { server.stop() }

  #expect(try ServiceIPC.runEditorWorkflow("open", configurationDigest: digest, at: endpoint) == .succeeded)
  #expect(try ServiceIPC.runEditorWorkflow("empty", configurationDigest: digest, at: endpoint) == .noOp)
  #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
    try ServiceIPC.runEditorWorkflow("pending", configurationDigest: digest, at: endpoint)
  }
  #expect(throws: ServiceIPC.Failure.configurationMismatch) {
    try ServiceIPC.runEditorWorkflow("open", configurationDigest: Data(repeating: 0, count: 32), at: endpoint)
  }
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runEditorWorkflow("open", configurationDigest: Data(), at: endpoint)
  }
}

@Test @MainActor func sdkCanRecoverAKnownRunIDAfterLosingItsReply() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let recorded = OSAllocatedUnfairLock(initialState: [UUID]())
  let server = try testPeer(at: endpoint) { request in
    switch request.method {
    case "workflow.run-tracked":
      recorded.withLock { $0.append(request.requestID) }
      return nil
    case "run.status":
      guard let id = request.runID, id == recorded.withLock({ $0.first }) else {
        return .failed(.runNotFound, requestID: request.requestID)
      }

      return .init(requestID: request.requestID, run: .init(id: id, state: .succeeded))
    default:
      return .failed(.runNotFound, requestID: request.requestID)
    }
  }
  defer { server.cancel() }

  let id = UUID()
  #expect(throws: ServiceIPC.Failure.workflowOutcomeUnknown) {
    try ServiceIPC.runWorkflow("workflow", requestID: id, at: endpoint)
  }
  #expect(try ServiceIPC.runStatus(id, at: endpoint).run == .init(id: id, state: .succeeded))
  #expect(recorded.withLock { $0 } == [id])
}

@Test @MainActor func blockingRunsKeepTheirReplyShapeAndExposeTerminalOutcomes() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let stdout = String(repeating: "private stdout\n", count: 1024)
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { _ in .noOp }, runCommand: {
    id, _, app, includeOutput throws(ServiceIPC.Failure) in
    switch id {
    case .runShortcut: return .init(.succeeded, output: includeOutput ? stdout : nil)
    case .openURL: return .init(app == "com.example.fixture" ? .succeeded : .noOp)
    default: throw .commandFailed
    }
  }, status: runTestStatus)
  defer { server.stop() }

  let workflowID = UUID()
  let workflow = try ServiceIPC.runWorkflow("workflow", requestID: workflowID, at: endpoint)
  #expect(workflow.requestID == workflowID)
  #expect(workflow.workflowRun == .noOp)
  #expect(workflow.run == nil)
  #expect(try ServiceIPC.runStatus(workflowID, at: endpoint).run == .init(id: workflowID, state: .noOp))

  let commandID = UUID()
  let command = try ServiceIPC.runCommand(
    "shortcut.run", argument: "shortcut", includeOutput: true, requestID: commandID, at: endpoint,
  )
  #expect(command.requestID == commandID)
  #expect(command.commandRun == .succeeded)
  #expect(command.commandOutput == stdout)
  #expect(command.run == nil)
  let lookup = try ServiceIPC.runStatus(commandID, at: endpoint)
  #expect(lookup.run == .init(id: commandID, state: .succeeded))
  #expect(lookup.commandOutput == nil)
  #expect(lookup.commandRun == nil)
  #expect(try ServiceIPC.cancelRun(commandID, at: endpoint).run == lookup.run)
  #expect(try ServiceIPC.runCommand(
    "open.url", argument: "https://example.com", applicationBundleID: "com.example.fixture", requestID: UUID(),
    at: endpoint,
  )
  .commandRun == .succeeded)

  let failedID = UUID()
  #expect(try ServiceIPC.runCommand("window.fill", requestID: failedID, at: endpoint).error == .commandFailed)
  #expect(try ServiceIPC.runStatus(failedID, at: endpoint).run == .init(
    id: failedID, state: .failed, error: .commandFailed,
  ))
  #expect(try ServiceIPC.runWorkflow("workflow", requestID: failedID, at: endpoint).error == .runIDAlreadyExists)

  let missingID = UUID()
  #expect(try ServiceIPC.runStatus(missingID, at: endpoint).error == .runNotFound)
  #expect(try ServiceIPC.cancelRun(missingID, at: endpoint).error == .runNotFound)
}

@Test(.timeLimit(.minutes(1)))
@MainActor
func detachedCommandAcknowledgesBeforeCompletionAndKeepsTheAppTarget() async throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let (release, releaseRun) = AsyncStream<Void>.makeStream()
  defer { releaseRun.finish() }
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { _ in .noOp }, runCommand: {
    id, argument, app, includeOutput in
    for await _ in release {}
    let matched = id == .openURL && argument == "https://example.com/" && app == "com.example.fixture" && !includeOutput
    return .init(matched ? .succeeded : .noOp)
  }, status: runTestStatus)
  defer { server.stop() }

  let id = UUID()
  let accepted = try ServiceIPC.runCommand(
    "open.url", argument: "https://example.com/", applicationBundleID: "com.example.fixture",
    detach: true, requestID: id, at: endpoint,
  )
  #expect(accepted.requestID == id)
  #expect(accepted.run == .init(id: id, state: .running))
  #expect(accepted.commandRun == nil)
  #expect(try ServiceIPC.runStatus(id, at: endpoint).run == accepted.run)
  #expect(try ServiceIPC.runWorkflow("workflow", detach: true, requestID: id, at: endpoint)
    .error == .runIDAlreadyExists)
  #expect(try ServiceIPC.runCommand(
    "window.fill", applicationBundleID: "com.example.fixture", detach: true, requestID: UUID(), at: endpoint,
  )
  .error == .invalidRequest)
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runCommand("shortcut.run", argument: "shortcut", includeOutput: true, detach: true, at: endpoint)
  }

  releaseRun.finish()
  let completed = try await waitForRun(id, state: .succeeded, at: endpoint)
  #expect(completed.error == nil)
  #expect(try ServiceIPC.runCommand("window.fill", detach: true, requestID: id, at: endpoint)
    .error == .runIDAlreadyExists)
}

@Test(.timeLimit(.minutes(1)), arguments: [true, false])
@MainActor
func cancellationIsIdempotentAndReportsTheHostsActualOutcome(_ observesCancellation: Bool) async throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let (started, signalStarted) = AsyncStream<Void>.makeStream()
  let (release, releaseRun) = AsyncStream<Void>.makeStream()
  defer { releaseRun.finish() }
  // The fixture waits independently of cancellation so the pending state remains observable.
  let gate = Task.detached { for await _ in release {} }
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { _ async throws(ServiceIPC.Failure) in
    signalStarted.finish()
    await gate.value
    if observesCancellation, Task.isCancelled { throw .runCancelled }
    return .succeeded
  }, status: runTestStatus)
  defer { server.stop() }

  let id = UUID()
  let blocking = Task.detached { try ServiceIPC.runWorkflow("workflow", requestID: id, at: endpoint) }
  for await _ in started {}
  #expect(try ServiceIPC.runStatus(id, at: endpoint).run == .init(id: id, state: .running))
  let requested = ServiceIPC.Run(id: id, state: .cancellationRequested)
  #expect(try ServiceIPC.cancelRun(id, at: endpoint).run == requested)
  #expect(try ServiceIPC.cancelRun(id, at: endpoint).run == requested)
  #expect(try ServiceIPC.runStatus(id, at: endpoint).run == requested)

  releaseRun.finish()
  let reply = try await blocking.value
  #expect(reply.error == (observesCancellation ? .runCancelled : nil))
  #expect(reply.workflowRun == (observesCancellation ? nil : .succeeded))
  let expected = ServiceIPC.Run(
    id: id, state: observesCancellation ? .cancelled : .succeeded, error: observesCancellation ? .runCancelled : nil,
  )
  #expect(try ServiceIPC.runStatus(id, at: endpoint).run == expected)
  #expect(try ServiceIPC.cancelRun(id, at: endpoint).run == expected)
}

@Test(.timeLimit(.minutes(1)))
@MainActor
func detachedRunRemainsDiscoverableWhenTheClientDiscardsTheReply() async throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let (started, signalStarted) = AsyncStream<Void>.makeStream()
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { _ in
    signalStarted.finish()
    return .succeeded
  }, status: runTestStatus)
  defer { server.stop() }

  let id = UUID()
  do {
    let client = try ServiceIPC.Socket.open()
    defer { close(client) }
    let deadline = DispatchTime.now() + .seconds(2)
    try ServiceIPC.Socket.connect(client, to: endpoint.socket, deadline: deadline)
    try ServiceIPC.Socket.send(ServiceIPC.Request(
      protocolVersion: ServiceIPC.protocolVersion, requestID: id,
      method: ServiceIPC.Method.workflowRunDetached.rawValue, workflowID: "workflow",
    ), to: client, deadline: deadline)
    // Keep the peer connected through authentication, then close without reading the acknowledgement.
    for await _ in started {}
  }
  let completed = try await waitForRun(id, state: .succeeded, at: endpoint)
  #expect(completed.id == id)
}

@Test(.timeLimit(.minutes(1))) func stoppingCancelsWorkAndClosesPendingBlockingReplies() async throws {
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

@Test(.timeLimit(.minutes(1))) func stoppingBeforeExecutionIsClaimedPreventsHostInvocation() async throws {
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
  releaseWorker.finish()
  await task.value
}

@Test(.timeLimit(.minutes(1)))
@MainActor
func completedHistoryEvictsStatusButPreservesActiveRunsAndReservedIDs() async throws {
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
func exhaustingRunIDReservationsFailsClosedWithoutBlockingLegacyRuns() throws {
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

@MainActor
private func waitForRun(
  _ id: UUID, state: ServiceIPC.Run.State, at endpoint: ServiceIPC.Endpoint,
) async throws -> ServiceIPC.Run {
  let deadline = ContinuousClock.now + .seconds(2)
  while ContinuousClock.now < deadline {
    if let run = try ServiceIPC.runStatus(id, at: endpoint).run, run.state == state { return run }
    try await Task.sleep(for: .milliseconds(10))
  }
  throw ServiceIPC.Failure.timedOut
}

private func runTestStatus() -> ServiceIPC.Status {
  .init(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)
}

func testPeer(
  at endpoint: ServiceIPC.Endpoint, reply: @escaping @Sendable (ServiceIPC.Request) -> ServiceIPC.Response?,
) throws -> any DispatchSourceRead {
  try testWirePeer(at: endpoint) { bytes in
    reply(try JSONDecoder().decode(ServiceIPC.Request.self, from: bytes))
  }
}

func testWirePeer(
  at endpoint: ServiceIPC.Endpoint, reply: @escaping @Sendable (Data) throws -> ServiceIPC.Response?,
) throws -> any DispatchSourceRead {
  try endpoint.validateDirectory(create: true)
  let listener = try ServiceIPC.Socket.open()
  do {
    guard try ServiceIPC.Socket.withAddress(endpoint.socket, { bind(listener, $0, $1) }) == 0,
          listen(listener, 8) == 0 else { throw ServiceIPC.Failure.transportError }
  } catch {
    close(listener)
    throw error
  }
  let source = DispatchSource.makeReadSource(
    fileDescriptor: listener,
    queue: DispatchQueue(label: "ServiceIPCTestPeer")
  )
  source.setEventHandler {
    let client = accept(listener, nil, nil)
    guard client >= 0 else { return }

    defer { close(client) }
    let deadline = DispatchTime.now() + .seconds(2)
    do {
      try ServiceIPC.Socket.configure(client)
      let bytes = try ServiceIPC.Socket.receive(client, deadline: deadline)
      if let response = try reply(bytes) {
        try ServiceIPC.Socket.send(response, to: client, deadline: deadline)
      }
    } catch {
      Issue.record("Test peer could not exchange a frame: \(error)")
    }
  }
  source.setCancelHandler { close(listener) }
  source.activate()
  return source
}
