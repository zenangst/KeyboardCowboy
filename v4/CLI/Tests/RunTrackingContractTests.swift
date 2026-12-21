import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test func `explicit run I ds preserve blocking output and allow status lookup`() throws {
  let fixture = try EndpointFixture()
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { _ in .noOp }, runCommand: { _, _, _, output in
    .init(.succeeded, output: output ? "shortcut output" : nil)
  }, status: { loaded })
  defer { server.stop() }

  let run = try fixture.run(["workflow", "run", "fixture", "--json", "--run-id", chosenRunID.uuidString])
  #expect(run.code == 0)
  let response = try run.decode()
  #expect(response.requestID == chosenRunID)
  #expect(response.workflowRun == .noOp)

  let status = try fixture.run(["run", "status", chosenRunID.uuidString, "--json"])
  #expect(status.code == 0)
  let statusResponse = try status.decode()
  #expect(statusResponse.requestID != nil && statusResponse.requestID != chosenRunID)
  #expect(statusResponse.run == .init(id: chosenRunID, state: .noOp))

  let cancel = try fixture.run(["run", "cancel", chosenRunID.uuidString])
  #expect(cancel.code == 0)
  #expect(cancel.stdout == "\(chosenRunID.uuidString)\tnoOp\n")
  #expect(cancel.stderr.isEmpty)

  let duplicate = try fixture.run([
    "workflow",
    "run",
    "fixture",
    "--detach",
    "--run-id",
    chosenRunID.uuidString,
    "--json",
  ])
  #expect(duplicate.code == 4)
  #expect(try duplicate.decode().error == .runIDAlreadyExists)
  #expect(try duplicate.decode().requestID == chosenRunID)

  for verb in ["status", "cancel"] {
    let missing = try fixture.run(["run", verb, UUID().uuidString, "--json"])
    #expect(missing.code == 4)
    #expect(try missing.decode().error == .runNotFound)
  }

  let output = try fixture.run(["command", "run", "shortcut.run", "fixture", "--output", "--run-id", UUID().uuidString])
  #expect(output.code == 0)
  #expect(output.stdout == "shortcut output")
  #expect(output.stderr.isEmpty)

  let detached = try fixture.run(["command", "run", "shortcut.run", "fixture", "--detach", "--json"])
  #expect(detached.code == 0)
  let detachedResponse = try detached.decode()
  #expect(try #require(detachedResponse.run).id == detachedResponse.requestID)
  #expect(detachedResponse.commandOutput == nil)
}

@Test(arguments: [
  (["workflow", "run", "fixture"], "workflow.run"),
  (["command", "run", "window.focus.cycle-stack"], "command.run"),
  (["command", "run", "open.url", "https://example.com", "--app", "com.example.fixture"], "command.run-in-app"),
  (["command", "run", "shortcut.run", "fixture", "--output"], "command.run-with-output"),
])
func `older service accepts default runs but rejects explicit run IDs`(
  arguments: [String],
  legacyMethod: String,
) throws {
  let fixture = try EndpointFixture()
  for explicitRunID in [false, true] {
    let flags = explicitRunID ? ["--run-id", chosenRunID.uuidString] : []
    let result = try fixture.runWithReply(arguments + flags + ["--json"]) { request in
      if explicitRunID {
        #expect(request.requestID == chosenRunID)
        #expect(request.method == "\(legacyMethod)-tracked")
      } else {
        #expect(request.method == legacyMethod)
      }

      // An older Service executes only the legacy methods.
      switch request.method {
      case "workflow.run":
        return .init(requestID: request.requestID, workflowRun: .succeeded)
      case "command.run", "command.run-in-app":
        return .init(requestID: request.requestID, commandRun: .succeeded)
      case "command.run-with-output":
        return .init(requestID: request.requestID, commandRun: .succeeded, commandOutput: "shortcut output")
      default:
        return .failed(.unsupportedMethod, requestID: request.requestID)
      }
    }
    let response = try result.decode()
    if explicitRunID {
      #expect(result.code == 4)
      #expect(response.error == .unsupportedMethod)
      #expect(response.requestID == chosenRunID)
    } else {
      #expect(result.code == 0)
      #expect(response.error == nil)
    }
  }
}

@Test func `detached run can be cancelled by another invocation`() throws {
  let fixture = try EndpointFixture()
  let (release, continuation) = AsyncStream<Void>.makeStream()
  let started = DispatchSemaphore(value: 0)
  let cancelled = DispatchSemaphore(value: 0)
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { _ throws(ServiceIPC.Failure) in
    started.signal()
    for await _ in release { break }
    if Task.isCancelled {
      cancelled.signal()
      throw .runCancelled
    }
    return .succeeded
  }, status: { loaded })
  defer { server.stop() }
  defer { continuation.finish() }

  let detach = try fixture.run(["workflow", "run", "fixture", "--run-id", chosenRunID.uuidString, "--detach"])
  #expect(detach.code == 0)
  #expect(detach.stdout == "\(chosenRunID.uuidString)\trunning\n")
  #expect(detach.stderr.isEmpty)
  try #require(started.wait(timeout: .now() + .seconds(2)) == .success)

  let status = try fixture.run(["run", "status", chosenRunID.uuidString])
  #expect(status.code == 0)
  #expect(status.stdout == "\(chosenRunID.uuidString)\trunning\n")

  let cancel = try fixture.run(["run", "cancel", chosenRunID.uuidString, "--json"])
  #expect(cancel.code == 0)
  let response = try cancel.decode()
  #expect(response.requestID != nil && response.requestID != chosenRunID)
  let run = try #require(response.run)
  #expect(run.id == chosenRunID)
  #expect(run.state == .cancellationRequested || run.state == .cancelled)
  #expect(cancelled.wait(timeout: .now() + .seconds(2)) == .success)
}
