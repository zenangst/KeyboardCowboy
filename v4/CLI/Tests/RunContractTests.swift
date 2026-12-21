import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test func `run replies preserve outcomes and failures`() throws {
  let fixture = try EndpointFixture()
  let server = try outcomeServer(fixture)
  defer { server.stop() }

  let workflow = try fixture.run(["workflow", "run", "exact id", "--json"])
  #expect(workflow.code == 0)
  #expect(try workflow.decode().workflowRun == .succeeded)
  let noOp = try fixture.run(["workflow", "run", "unchanged", "--json"])
  #expect(noOp.code == 0)
  #expect(try noOp.decode().workflowRun == .noOp)
  let command = try fixture.run([
    "command",
    "run",
    "open.file",
    "/tmp/a file.txt",
    "--app",
    "com.example.fixture",
    "--json",
  ])
  #expect(command.code == 0)
  #expect(try command.decode().commandRun == .succeeded)
  for args in [
    ["open.app", "com.example.fixture", "--switch-space"],
    ["open.app.in-space", "com.example.fixture"],
    ["text.insert", "--output"],
    ["text.insert", "--json"],
    ["text.insert", "--", "--json"],
  ] {
    let result = try fixture.run(["command", "run"] + args + ["--json"])
    #expect(result.code == 0)
    #expect(try result.decode().commandRun == .succeeded)
  }
  let literal = try fixture.run(["command", "run", "text.insert", "--", "--json"])
  #expect(literal.code == 0 && literal.stdout.isEmpty && literal.stderr.isEmpty)
  let silent = try fixture.run(["command", "run", "window.focus.next-in-space"])
  #expect(silent.code == 0)
  #expect(silent.stdout.isEmpty && silent.stderr.isEmpty)
  let commands = try fixture.run(["command", "list", "--json"])
  #expect(commands.code == 0)
  #expect(try commands.decode().commandList == ServiceIPC.CommandID.allCases.map(\.rawValue))

  try checkRunFailures(fixture)
}

private func outcomeServer(_ fixture: EndpointFixture) throws -> ServiceIPC.Server {
  try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { id throws(ServiceIPC.Failure) in
    switch id {
    case "exact id": .succeeded
    case "unchanged": .noOp
    case "denied": throw .accessibilityRequired
    default: throw .workflowNotFound
    }
  }, runCommand: { id, argument, bundleID, _ throws(ServiceIPC.Failure) in
    switch (id, argument, bundleID) {
    case (.openFile, "/tmp/a file.txt", "com.example.fixture"): .init(.succeeded)
    case (.openAppInSpace, "com.example.fixture", nil): .init(.succeeded)
    case (.insertText, "--output", nil), (.insertText, "--json", nil): .init(.succeeded)
    case (.nextWindowInSpace, nil, nil): .init(.noOp)
    case (.previousWindowInSpace, nil, nil): throw .commandFailed
    default: throw .invalidRequest
    }
  }, status: { loaded })
}

private func checkRunFailures(_ fixture: EndpointFixture) throws {
  for (args, expected) in [
    (["workflow", "run", "denied"], ServiceIPC.Failure.accessibilityRequired),
    (["workflow", "run", "exact"], .workflowNotFound),
    (["command", "run", "window.focus.previous-in-space"], .commandFailed),
    (["command", "run", "unknown.command"], .commandNotFound),
  ] {
    let json = try fixture.run(args + ["--json"])
    #expect(json.code == 4)
    #expect(try json.decode().error == expected)
    #expect(try json.decode().requestID != nil)
    let plain = try fixture.run(args)
    #expect(plain.code == 4)
    #expect(plain.stdout.isEmpty)
    #expect(plain.stderr.contains(expected.localizedDescription))
  }
}

@Test func `reply timeout does not cancel or retry submitted work`() throws {
  let fixture = try EndpointFixture()
  let calls = OSAllocatedUnfairLock(initialState: 0)
  let (release, continuation) = AsyncStream<Void>.makeStream()
  let finished = DispatchSemaphore(value: 0)
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { _ throws(ServiceIPC.Failure) in
    calls.withLock { $0 += 1 }
    for await _ in release { break }
    guard !Task.isCancelled else { throw .workflowFailed }

    finished.signal()
    return .succeeded
  }, status: { loaded })
  defer { server.stop() }
  defer { continuation.finish() }

  let result = try fixture.run(["workflow", "run", "fixture", "--run-id", chosenRunID.uuidString, "--json"])
  #expect(result.code == 4)
  #expect(try result.decode().error == .workflowOutcomeUnknown)
  #expect(try result.decode().requestID == chosenRunID)
  #expect(calls.withLock { $0 } == 1)
  #expect(finished.wait(timeout: .now()) == .timedOut)
  continuation.yield(())
  #expect(finished.wait(timeout: .now() + .seconds(2)) == .success)
  #expect(calls.withLock { $0 } == 1)
}

@Test func `unexpected reply payload does not report success`() throws {
  for (arguments, expected) in [
    (["status"], ServiceIPC.Failure.invalidResponse),
    (["command", "run", "window.focus.cycle-stack"], .commandOutcomeUnknown),
  ] {
    let fixture = try EndpointFixture()
    let result = try fixture.runWithReply(arguments + ["--json"]) { request in
      .init(requestID: request.requestID, workflowRun: .succeeded)
    }
    #expect(result.code == 4)
    let response = try result.decode()
    #expect(response.error == expected)
    #expect(response.workflowRun == nil)
    if expected == .commandOutcomeUnknown {
      #expect(response.requestID != nil)
    }
  }
}

@Test(arguments: [
  ["--", "--json"], ["--", "--detach"], ["--", "--run-id"], ["--output"], ["--", "--output"], ["--", "--"],
  ["--help"], ["-h"],
])
func `text flag operand is kept separate from run suffix`(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let text = try #require(arguments.last)
  let server = try ServiceIPC.Server(
    at: fixture.endpoint,
    runCommand: { id, argument, _, _ throws(ServiceIPC.Failure) in
      guard id == .insertText, argument == text else { throw .invalidRequest }

      return .init(.succeeded)
    },
    status: { loaded },
  )
  defer { server.stop() }

  let blocking = try fixture.run(["command", "run", "text.insert"] + arguments)
  #expect(blocking.code == 0)
  #expect(blocking.stdout.isEmpty && blocking.stderr.isEmpty)

  let blockingJSON = try fixture.run(["command", "run", "text.insert"] + arguments + ["--json"])
  #expect(blockingJSON.code == 0)
  #expect(try blockingJSON.decode().commandRun == .succeeded)

  // A wire fixture makes the detached operand assertion independent of when execution starts.
  let wireFixture = try EndpointFixture()
  let detached = try wireFixture.runWithReply(
    ["command", "run", "text.insert"] + arguments + ["--json", "--detach", "--run-id", chosenRunID.uuidString],
  ) { request in
    #expect(request.method == "command.run-detached")
    #expect(request.commandArgument == text)
    #expect(request.requestID == chosenRunID)
    return .init(requestID: request.requestID, run: .init(id: request.requestID, state: .running))
  }
  #expect(detached.code == 0)
  #expect(try detached.decode().run == .init(id: chosenRunID, state: .running))
}

@Test func `ambiguous replies report stable run IDs`() throws {
  for json in [false, true] {
    let fixture = try EndpointFixture()
    let flags = json ? ["--json"] : []
    let arguments = ["command", "run", "window.focus.cycle-stack", "--detach", "--run-id", chosenRunID.uuidString]
    let detached = try fixture.runWithReply(arguments + flags) { request in
      #expect(request.requestID == chosenRunID)
      return .init(requestID: request.requestID)
    }
    #expect(detached.code == 4)
    if json {
      #expect(try detached.decode().error == .commandOutcomeUnknown)
      #expect(try detached.decode().requestID == chosenRunID)
    } else {
      #expect(detached.stdout.isEmpty)
      #expect(detached.stderr == """
      \(ServiceIPC.Failure.commandOutcomeUnknown.localizedDescription)
      Run ID: \(chosenRunID.uuidString)
      Do not resubmit. Check with: kc run status \(chosenRunID.uuidString)

      """)
    }

    let cancel = try fixture.runWithReply(["run", "cancel", chosenRunID.uuidString] + flags) { request in
      #expect(request.requestID != chosenRunID)
      #expect(request.runID == chosenRunID)
      return .init(requestID: request.requestID)
    }
    #expect(cancel.code == 4)
    if json {
      #expect(try cancel.decode().error == .invalidResponse)
      #expect(try cancel.decode().requestID == nil)
      let object = try JSONSerialization.jsonObject(with: Data(cancel.stdout.utf8)) as? [String: Any]
      #expect(object?["runID"] as? String == chosenRunID.uuidString)
    } else {
      #expect(cancel.stdout.isEmpty)
      #expect(cancel.stderr.contains("Do not resubmit. Check with: kc run status \(chosenRunID.uuidString)"))
    }
  }
}

@Test func `unknown outcome uses generated run ID for lookup`() throws {
  let fixture = try EndpointFixture()
  var submittedID: UUID?
  let result = try fixture.runWithReply(["command", "run", "window.focus.cycle-stack"]) { request in
    submittedID = request.requestID
    return .failed(.commandOutcomeUnknown, requestID: request.requestID)
  }
  let runID = try #require(submittedID).uuidString
  #expect(result.code == 4)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.contains("Do not resubmit. Check with: kc run status \(runID)\n"))

  let query = try fixture.runWithReply(["workflow", "list"]) { request in
    .failed(.responseTooLarge, requestID: request.requestID)
  }
  #expect(query.code == 4)
  #expect(query.stderr == ServiceIPC.Failure.responseTooLarge.localizedDescription + "\n")
}

@Test func `shortcut output is opt in and keeps empty output distinct from failure`() throws {
  let fixture = try EndpointFixture()
  let output = "  🧪\nsecond line"
  let server = try ServiceIPC.Server(
    at: fixture.endpoint,
    runCommand: { _, argument, _, includeOutput throws(ServiceIPC.Failure) in
      guard includeOutput else { return .init(.succeeded) }

      switch argument {
      case "text": return .init(.succeeded, output: output)
      case "empty": return .init(.succeeded, output: "")
      case "unavailable": return .init(.succeeded)
      default: throw .commandFailed
      }
    },
    status: { loaded },
  )
  defer { server.stop() }

  let prefix = ["command", "run", "shortcut.run"]
  let normal = try fixture.run(prefix + ["text", "--json"])
  #expect(normal.code == 0)
  #expect(try normal.decode().commandRun == .succeeded)
  #expect(try normal.decode().commandOutput == nil)
  for (argument, expected) in [("text", output), ("empty", "")] {
    let plain = try fixture.run(prefix + [argument, "--output"])
    #expect(plain.code == 0)
    #expect(plain.stdout == expected)
    #expect(plain.stderr.isEmpty)
    let json = try fixture.run(prefix + [argument, "--output", "--json"])
    #expect(json.code == 0)
    #expect(try json.decode().commandRun == .succeeded)
    #expect(try json.decode().commandOutput == expected)
  }
  for (argument, expected) in [
    ("unavailable", ServiceIPC.Failure.shortcutOutputUnavailable), ("failed", .commandFailed),
  ] {
    let json = try fixture.run(prefix + [argument, "--output", "--json"])
    #expect(json.code == 4)
    #expect(try json.decode().error == expected)
    #expect(try json.decode().commandOutput == nil)
  }
}

@Test func `interrupting the client leaves submitted work running`() throws {
  let fixture = try EndpointFixture()
  let (release, continuation) = AsyncStream<Void>.makeStream()
  let started = DispatchSemaphore(value: 0)
  let finished = DispatchSemaphore(value: 0)
  let server = try ServiceIPC.Server(at: fixture.endpoint, runCommand: { _, _, _, _ throws(ServiceIPC.Failure) in
    started.signal()
    for await _ in release { break }
    guard !Task.isCancelled else { throw .commandFailed }

    finished.signal()
    return .init(.succeeded)
  }, status: { loaded })
  defer { server.stop() }
  defer { continuation.finish() }

  let result = try fixture.run(["command", "run", "window.focus.cycle-stack", "--json"]) { process in
    #expect(started.wait(timeout: .now() + .seconds(3)) == .success)
    #expect(kill(process.processIdentifier, SIGINT) == 0)
  }
  #expect(result.reason == .uncaughtSignal)
  #expect(result.code == SIGINT)
  #expect(result.stdout.isEmpty && result.stderr.isEmpty)
  #expect(finished.wait(timeout: .now()) == .timedOut)
  continuation.yield(())
  #expect(finished.wait(timeout: .now() + .seconds(2)) == .success)
}
