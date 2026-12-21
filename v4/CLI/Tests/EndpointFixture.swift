import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

let loaded = ServiceIPC.Status(serviceVersion: "fixture", configuration: .loaded, hasSnapshot: true)

let chosenRunID = UUID(uuidString: "158E8B41-20D4-4646-A543-ABBC10387C56")!

let nativeSelectors = [
  (["display", "get", "\(UInt32.max)"], "display.get"),
  (["display", "list", "--space", "\(UInt64.max)"], "display.list-on-space"),
  (["display", "list", "--window", "\(UInt32.max)"], "display.list-on-window"),
  (["space", "get", "\(UInt64.max)"], "space.get"),
  (["space", "list", "--display", "\(UInt32.max)"], "space.list-on-display"),
  (["space", "list", "--window", "\(UInt32.max)"], "space.list-for-window"),
  (["window", "get", "\(UInt32.max)"], "window.get"),
  (["window", "list", "--display", "\(UInt32.max)"], "window.list-on-display"),
  (["window", "list", "--space", "\(UInt64.max)"], "window.list-on-space"),
]

let currentQueries = [
  (["display", "get", "current"], "display.current"),
  (["space", "get", "current"], "space.current"),
  (["window", "get", "current"], "window.current"),
]

let indexQueries = [
  (["display", "get", "index:0001"], "display.at-index"),
  (["space", "get", "index:\(UInt32.max)"], "space.at-index"),
]

let orderedSelectors = ["first", "last", "prev", "next"]
let orderedQueries = ["display", "space"].flatMap { command in
  orderedSelectors.map { ([command, "get", $0], "\(command).ordered") }
}

let positionQueries = ["north", "east", "south", "west", "mouse"].map {
  (["display", "get", $0], "display.position")
} + [(["space", "get", "mouse"], "space.mouse"), (["window", "get", "mouse"], "window.mouse")]

private final class BundleMarker: NSObject {}

final class EndpointFixture {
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

  func runWithReply(
    _ arguments: [String], expectedWindowFields: [ServiceIPC.WindowField]? = nil, expectedIndex: UInt32? = nil,
    expectedSelector: String? = nil,
    reply: (ServiceIPC.Request) throws -> ServiceIPC.Response,
  ) throws -> Result {
    try runWithWireReply(arguments) { bytes in
      if let expectedWindowFields {
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["protocolVersion", "requestID", "method", "windowID", "fields"])
        #expect(object["fields"] as? [String] == expectedWindowFields.map(\.rawValue))
      }
      if let expectedIndex {
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["protocolVersion", "requestID", "method", "index"])
        #expect(object["index"] as? UInt32 == expectedIndex)
      }
      if let expectedSelector {
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["protocolVersion", "requestID", "method", "selector"])
        #expect(object["selector"] as? String == expectedSelector)
      }
      return try reply(JSONDecoder().decode(ServiceIPC.Request.self, from: bytes))
    }
  }

  func runWithInventoryReply(
    _ arguments: [String], reply: (ServiceIPC.InventoryProjectionRequest) throws -> ServiceIPC.Response,
  ) throws -> Result {
    try runWithWireReply(arguments) { bytes in
      let request = try JSONDecoder().decode(ServiceIPC.InventoryProjectionRequest.self, from: bytes)
      #expect(request.method == "inventory.project")
      return try reply(request)
    }
  }

  private func runWithWireReply(
    _ arguments: [String], reply: (Data) throws -> ServiceIPC.Response,
  ) throws -> Result {
    try withListener { listener in
      try run(arguments) { _ in
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        try #require(poll(&ready, 1, 2000) == 1)
        let client = accept(listener, nil, nil)
        try #require(client >= 0)
        defer { close(client) }
        try ServiceIPC.Socket.configure(client)
        let deadline = DispatchTime.now() + .seconds(2)
        let bytes = try ServiceIPC.Socket.receive(client, deadline: deadline)
        try ServiceIPC.Socket.send(reply(bytes), to: client, deadline: deadline)
      }
    }
  }

  func withListener<Result>(_ body: (Int32) throws -> Result) throws -> Result {
    let listener = try ServiceIPC.Socket.open()
    defer { close(listener) }
    try #require(ServiceIPC.Socket.withAddress(endpoint.socket) { bind(listener, $0, $1) } == 0)
    defer { try? FileManager.default.removeItem(at: endpoint.socket) }
    try #require(listen(listener, 1) == 0)

    let result = try body(listener)
    // Detect any unexpected connection, including a retry or fallback to an older method.
    var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
    #expect(poll(&ready, 1, 0) == 0)
    return result
  }

  func run(_ arguments: [String], afterLaunch: (Process) throws -> Void = { _ in }) throws -> Result {
    let process = Process()
    process.executableURL = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appending(path: "kc")
    process.environment = ProcessInfo.processInfo
      .environment
      .merging(["KC_SOCKET_DIRECTORY": endpoint.directory.path]) { _, fixturePath in
        fixturePath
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
    return try Result(
      code: process.terminationStatus, reason: process.terminationReason,
      stdout: String(contentsOf: stdoutURL, encoding: .utf8),
      stderr: String(contentsOf: stderrURL, encoding: .utf8),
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
