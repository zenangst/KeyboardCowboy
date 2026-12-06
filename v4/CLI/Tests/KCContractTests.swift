import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

private let loaded = ServiceIPC.Status(serviceVersion: "fixture", configuration: .loaded, hasSnapshot: true)

@Test(arguments: [["--help"], ["workflow", "--help"], ["command", "-h"], ["command", "run", "--help"]])
func helpIsAvailableOffline(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.run(arguments)
  #expect(result.code == 0)
  #expect(result.stdout.hasPrefix("Usage: kc status"))
  #expect(result.stdout.contains("kc command run open.app.in-space <bundle-id> [--json]"))
  #expect(result.stderr.isEmpty)
}

@Test(arguments: [
  ["workflow", "run", "--json"], ["command", "run", "open.url", "https://example.com/", "--app", "--json"],
  ["command", "run", "text.insert"], ["command", "run", "text.insert", "--json"],
  ["status", "--unexpected", "--json"],
  ["command", "run", "text.insert", "literal", "--output"],
  ["command", "run", "text.insert", "", "--json"],
  ["command", "run", "shortcut.run", "--output", "--json"],
  ["command", "run", "open.app", "--switch-space"],
  ["command", "run", "open.url", "--app", "com.example.fixture"],
  ["command", "run", "mode.set", "--json", "--json"],
])
func invalidArgumentsPrintUsageWithoutConnecting(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.run(arguments)
  #expect(result.code == 2)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.hasPrefix("Usage:"))
}

@Test func offlineRequestsDoNotPretendToExecuteLocally() throws {
  let fixture = try EndpointFixture()
  for args in [["status"], ["workflow", "run", "fixture"], ["command", "run", "window.focus.cycle-stack"]] {
    let json = try fixture.run(args + ["--json"])
    #expect(json.code == 3)
    #expect(try json.decode().error == .unavailable)
    #expect(try json.decode().requestID == nil)
    let plain = try fixture.run(args)
    #expect(plain.code == 3)
    #expect(plain.stdout.isEmpty)
    #expect(plain.stderr.contains(ServiceIPC.Failure.unavailable.localizedDescription))
  }
}

@Test func statusAndDiscoveryUseTheLoadedSnapshot() throws {
  let fixture = try EndpointFixture()
  let row = ServiceIPC.WorkflowList.Row(
    configurationID: "config", groupID: "group", id: "exact id", name: "Saved workflow", isEnabled: false,
  )
  let list = ServiceIPC.WorkflowList(workflows: [row], isStale: true)
  let server = try ServiceIPC.Server(at: fixture.endpoint, workflowList: { list }) { loaded }
  defer { server.stop() }

  let status = try fixture.run(["status", "--json"])
  #expect(status.code == 0)
  #expect(try status.decode().status == loaded)
  #expect(try status.decode().requestID != nil)
  let json = try fixture.run(["workflow", "list", "--json"])
  #expect(json.code == 0)
  #expect(try json.decode().workflowList == list)
  let plain = try fixture.run(["workflow", "list"])
  #expect(plain.code == 0)
  #expect(plain.stdout == "exact id\tSaved workflow\tdisabled\n")
  #expect(plain.stderr.contains("last good workflow list"))

  let unsupported = try fixture.run(["command", "run", "open.file", "/tmp/a file.txt", "--app", "com.example.fixture", "--json"])
  #expect(unsupported.code == 4)
  #expect(try unsupported.decode().error == .unsupportedMethod)
}

@Test func runRepliesPreserveOutcomesAndFailures() throws {
  let fixture = try EndpointFixture()
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { id throws(ServiceIPC.Failure) in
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
    case (.insertText, "--output", nil): .init(.succeeded)
    case (.insertText, "--json", nil): .init(.succeeded)
    case (.nextWindowInSpace, nil, nil): .init(.noOp)
    case (.previousWindowInSpace, nil, nil): throw .commandFailed
    default: throw .invalidRequest
    }
  }) { loaded }
  defer { server.stop() }

  let workflow = try fixture.run(["workflow", "run", "exact id", "--json"])
  #expect(workflow.code == 0)
  #expect(try workflow.decode().workflowRun == .succeeded)
  let noOp = try fixture.run(["workflow", "run", "unchanged", "--json"])
  #expect(noOp.code == 0)
  #expect(try noOp.decode().workflowRun == .noOp)
  let command = try fixture.run(["command", "run", "open.file", "/tmp/a file.txt", "--app", "com.example.fixture", "--json"])
  #expect(command.code == 0)
  #expect(try command.decode().commandRun == .succeeded)
  for args in [
    ["open.app", "com.example.fixture", "--switch-space"],
    ["open.app.in-space", "com.example.fixture"],
    ["text.insert", "--output"],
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
  #expect(try commands.decode().commandList?.contains("open.file") == true)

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

@Test func replyTimeoutDoesNotCancelOrRetrySubmittedWork() throws {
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
  }) { loaded }
  defer { server.stop() }
  defer { continuation.finish() }

  let result = try fixture.run(["workflow", "run", "fixture", "--json"])
  #expect(result.code == 4)
  #expect(try result.decode().error == .workflowOutcomeUnknown)
  #expect(calls.withLock { $0 } == 1)
  #expect(finished.wait(timeout: .now()) == .timedOut)
  continuation.yield(())
  #expect(finished.wait(timeout: .now() + .seconds(2)) == .success)
  #expect(calls.withLock { $0 } == 1)
}

@Test func unexpectedReplyPayloadDoesNotReportSuccess() throws {
  for (arguments, expected) in [
    (["status"], ServiceIPC.Failure.invalidResponse),
    (["command", "run", "window.focus.cycle-stack"], .commandOutcomeUnknown),
  ] {
    let fixture = try EndpointFixture()
    let listener = try ServiceIPC.Socket.open()
    defer { close(listener) }
    try #require(ServiceIPC.Socket.withAddress(fixture.endpoint.socket, { bind(listener, $0, $1) }) == 0)
    try #require(listen(listener, 1) == 0)

    let result = try fixture.run(arguments + ["--json"]) { _ in
      var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
      try #require(poll(&ready, 1, 2000) == 1)
      let client = accept(listener, nil, nil)
      try #require(client >= 0)
      defer { close(client) }
      try ServiceIPC.Socket.configure(client)
      let deadline = DispatchTime.now() + .seconds(2)
      let request = try ServiceIPC.Socket.receive(client, deadline: deadline)
      let decoded = try JSONDecoder().decode(ServiceIPC.Request.self, from: request)
      let response = ServiceIPC.Response(requestID: decoded.requestID, workflowRun: .succeeded)
      try ServiceIPC.Socket.send(response, to: client, deadline: deadline)
    }
    #expect(result.code == 4)
    let response = try result.decode()
    #expect(response.error == expected)
    #expect(response.workflowRun == nil)
  }
}

@Test func shortcutOutputIsOptInAndKeepsEmptyOutputDistinctFromFailure() throws {
  let fixture = try EndpointFixture()
  let output = "  🧪\nsecond line"
  let server = try ServiceIPC.Server(at: fixture.endpoint, runCommand: { _, argument, _, includeOutput throws(ServiceIPC.Failure) in
    guard includeOutput else { return .init(.succeeded) }

    switch argument {
    case "text": return .init(.succeeded, output: output)
    case "empty": return .init(.succeeded, output: "")
    case "unavailable": return .init(.succeeded)
    default: throw .commandFailed
    }
  }) { loaded }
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

@Test func interruptingTheClientLeavesSubmittedWorkRunning() throws {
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
  }) { loaded }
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

private final class BundleMarker: NSObject {}

private final class EndpointFixture {
  let endpoint: ServiceIPC.Endpoint

  init() throws {
    // Keep the path within sockaddr_un's limit even when SwiftPM uses a long build path.
    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "kc-" + UUID().uuidString.prefix(10))
    endpoint = .init(directory: directory)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700],
    )
  }

  deinit { try? FileManager.default.removeItem(at: endpoint.directory) }

  func run(_ arguments: [String], afterLaunch: (Process) throws -> Void = { _ in }) throws -> Result {
    let process = Process()
    process.executableURL = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appending(path: "kc")
    process.environment = ProcessInfo.processInfo.environment.merging(["KC_SOCKET_DIRECTORY": endpoint.directory.path]) {
      _, fixturePath in fixturePath
    }
    process.arguments = arguments
    let stdoutURL = endpoint.directory.appending(path: "stdout")
    let stderrURL = endpoint.directory.appending(path: "stderr")
    try Data().write(to: stdoutURL)
    try Data().write(to: stderrURL)
    let stdout = try FileHandle(forWritingTo: stdoutURL)
    defer { try? stdout.close() }
    let stderr = try FileHandle(forWritingTo: stderrURL)
    defer { try? stderr.close() }
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    do {
      try afterLaunch(process)
    } catch {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
      throw error
    }
    process.waitUntilExit()
    return Result(
      code: process.terminationStatus, reason: process.terminationReason,
      stdout: String(decoding: try Data(contentsOf: stdoutURL), as: UTF8.self),
      stderr: String(decoding: try Data(contentsOf: stderrURL), as: UTF8.self),
    )
  }

  struct Result {
    let code: Int32
    let reason: Process.TerminationReason
    let stdout: String
    let stderr: String

    func decode() throws -> ServiceIPC.Response {
      #expect(stderr.isEmpty)
      #expect(stdout.split(separator: "\n", omittingEmptySubsequences: false).count == 2)
      let response = try JSONDecoder().decode(ServiceIPC.Response.self, from: Data(stdout.utf8))
      #expect(response.protocolVersion == ServiceIPC.protocolVersion)
      return response
    }
  }
}
