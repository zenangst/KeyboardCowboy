import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test @MainActor func `lists and runs only allowlisted commands`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(
    at: endpoint,
    runCommand: { id, argument, bundleID, _ async throws(ServiceIPC.Failure) in
      switch id {
      case .nextWindowInSpace: .init(.noOp)
      case .previousWindowInSpace: throw .commandFailed
      case .lastFocusedWindow: .init(argument == "--across-spaces" ? .succeeded : .noOp)
      default: commandResult(id, argument: argument, bundleID: bundleID)
      }
    },
    status: { status },
  )
  defer { server.stop() }

  let listed = try #require(try ServiceIPC.commandList(at: endpoint).commandList)
  try checkListedCommands(listed, at: endpoint)
  try checkOpenCommands(at: endpoint)
  try checkCommandArguments(listed, at: endpoint)
}

private func commandResult(
  _ id: ServiceIPC.CommandID, argument: String?, bundleID: String?,
) -> ServiceIPC.CommandResult {
  switch id {
  case .openApp, .openAppInSpace: return .init(argument == "com.example.fixture" ? .succeeded : .noOp)
  case .openURL, .openFile:
    let expected = id == .openURL ? "https://example.com/" : "/tmp/a file.txt"
    return .init(argument == expected && bundleID == "com.example.fixture" ? .succeeded : .noOp)
  case .typeText: return .init(argument == "one two" ? .succeeded : .noOp)
  case .runShortcut: return .init(argument == "00000000-0000-0000-0000-000000000000" ? .succeeded : .noOp)
  case .desktopSpace, .moveWindowToDesktop: return .init(argument == "3" ? .succeeded : .noOp)
  case .nextSpace, .previousSpace: return .init(argument == "--wrap" ? .noOp : .succeeded)
  default: return .init(.succeeded)
  }
}

@MainActor private func checkListedCommands(_ listed: [String], at endpoint: ServiceIPC.Endpoint) throws {
  let id = "window.focus.cycle-stack"
  let next = "window.focus.next-in-space"
  let previous = "window.focus.previous-in-space"
  let last = "window.focus.last"
  let previousInStack = "window.focus.previous-in-stack"
  let fill = "window.fill"
  let center = "window.center"
  #expect(listed == ServiceIPC.CommandID.allCases.map(\.rawValue))
  #expect(Array(listed.prefix(7)) == [id, next, previous, last, previousInStack, fill, center])
  #expect([
    "window.focus.left",
    "window.tile.top-left",
    "window.arrange.quarters",
    "window.move.next-display",
    "window.tidy",
    "window.fill-all",
    "window.minimize-all",
  ].allSatisfy(listed.contains))
  let reply = try ServiceIPC.runCommand(id, at: endpoint)
  #expect(reply.commandRun == .succeeded)
  #expect(reply.workflowRun == nil)
  #expect(try ServiceIPC.runCommand(next, at: endpoint).commandRun == .noOp)
  #expect(try ServiceIPC.runCommand(previous, at: endpoint).error == .commandFailed)
  #expect(try ServiceIPC.runCommand(last, at: endpoint).commandRun == .noOp)
  #expect(try ServiceIPC.runCommand(last, argument: "--across-spaces", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand(last, argument: "--wrap", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand(previousInStack, at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand(fill, at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand(center, at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("unknown", at: endpoint).error == .commandNotFound)
  #expect(try ServiceIPC.runCommand("", at: endpoint).error == .invalidRequest)
}

@MainActor private func checkOpenCommands(at endpoint: ServiceIPC.Endpoint) throws {
  #expect(try ServiceIPC.runCommand("open.app", argument: "com.example.fixture", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("open.app", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("open.app.in-space", argument: "com.example.fixture", at: endpoint)
    .commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("open.app.in-space", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("open.url", argument: "", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("open.file", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("open.url", argument: "https://example.com/", at: endpoint).commandRun == .noOp)
  for (id, destination) in [("open.url", "https://example.com/"), ("open.file", "/tmp/a file.txt")] {
    #expect(try ServiceIPC.runCommand(
      id, argument: destination, applicationBundleID: "com.example.fixture", at: endpoint,
    )
    .commandRun == .succeeded)
    #expect(try ServiceIPC.runCommand(id, argument: destination, applicationBundleID: "", at: endpoint)
      .error == .invalidRequest)
  }
  #expect(try ServiceIPC.runCommand("window.fill", applicationBundleID: "com.example.fixture", at: endpoint)
    .error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("window.fill", argument: "unexpected", at: endpoint).error == .invalidRequest)
}

@MainActor private func checkCommandArguments(_ listed: [String], at endpoint: ServiceIPC.Endpoint) throws {
  #expect(try ServiceIPC.runCommand("text.type", argument: "one two", at: endpoint).commandRun == .succeeded)
  let oversizedText = String(repeating: "x", count: ServiceIPC.Socket.defaultFrameLimit + 1)
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runCommand("text.type", argument: oversizedText, at: endpoint)
  }
  #expect(try ServiceIPC.runCommand("text.paste", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "00000000-0000-0000-0000-000000000000", at: endpoint)
    .commandRun
    == .succeeded)
  #expect(try ServiceIPC.runCommand("shortcut.run", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("mode.set", argument: "layout", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("mode.set", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("mode.clear", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("mode.clear", argument: "layout", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("space.desktop", argument: "3", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("space.desktop", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.runCommand("window.move.to-desktop", argument: "3", at: endpoint).commandRun == .succeeded)
  #expect(try ServiceIPC.runCommand("window.move.to-desktop", at: endpoint).error == .invalidRequest)
  for id in ["space.next", "space.previous", "space.back"] {
    #expect(listed.contains(id))
    #expect(try ServiceIPC.runCommand(id, at: endpoint).commandRun == .succeeded)
    #expect(try ServiceIPC.runCommand(id, argument: "3", at: endpoint).error == .invalidRequest)
  }
  for id in ["space.next", "space.previous"] {
    #expect(try ServiceIPC.runCommand(id, argument: "--wrap", at: endpoint).commandRun == .noOp)
    #expect(try ServiceIPC.runCommand(id, argument: "--unknown", at: endpoint).error == .invalidRequest)
  }
  #expect(try ServiceIPC.runCommand("space.back", argument: "--wrap", at: endpoint).error == .invalidRequest)
  for id in ["app.close", "app.hide", "app.unhide"] {
    #expect(listed.contains(id))
    #expect(try ServiceIPC.runCommand(id, argument: "com.example.fixture", at: endpoint).commandRun == .succeeded)
    #expect(try ServiceIPC.runCommand(id, at: endpoint).error == .invalidRequest)
  }
}

@Test @MainActor func `malformed application target requests never dispatch`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let dispatches = OSAllocatedUnfairLock(initialState: 0)
  let server = try ServiceIPC.Server(at: endpoint, runCommand: { _, _, _, _ in
    dispatches.withLock { $0 += 1 }
    return .init(.succeeded)
  }, status: { status })
  defer { server.stop() }

  let requests: [[String: Any]] = [
    [:],
    ["applicationBundleID": ""],
    ["applicationBundleID": NSNull()],
    ["commandID": "window.fill", "applicationBundleID": "com.example.app"],
    ["applicationBundleID": "com.example.app", "workflowID": NSNull()],
    ["applicationBundleID": "com.example.app", "extra": true],
  ]
  for var fields in requests {
    let id = UUID()
    fields["requestID"] = id.uuidString
    fields["protocolVersion"] = ServiceIPC.protocolVersion
    fields["method"] = "command.run-in-app"
    if fields["commandID"] == nil {
      fields["commandID"] = "open.url"
      fields["commandArgument"] = "https://example.com/"
    }
    let descriptor = try ServiceIPC.Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try ServiceIPC.Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    var frame = try JSONSerialization.data(withJSONObject: fields)
    frame.append(0x0A)
    try ServiceIPC.Socket.sendFrame(frame, to: descriptor, deadline: deadline)
    let bytes = try ServiceIPC.Socket.receive(descriptor, deadline: deadline)
    let response = try JSONDecoder().decode(ServiceIPC.Response.self, from: bytes)
    #expect(response.requestID == id)
    #expect(response.error == .invalidRequest)
  }
  #expect(dispatches.withLock { $0 } == 0)
}

@Test @MainActor func `output requests are shortcut only and use A bounded response`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let text = String(repeating: "x", count: ServiceIPC.Socket.defaultFrameLimit + 1)
  let server = try ServiceIPC.Server(at: endpoint, runCommand: { _, argument, _, _ throws(ServiceIPC.Failure) in
    switch argument {
    case "over": .init(
        .succeeded,
        output: String(repeating: "x", count: ServiceIPC.Method.commandRunWithOutput.responseLimit),
      )
    default: .init(.succeeded, output: text)
    }
  }, status: { status })
  defer { server.stop() }

  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "any", at: endpoint).commandOutput == nil)
  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "any", includeOutput: true, at: endpoint)
    .commandOutput == text)
  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "over", includeOutput: true, at: endpoint)
    .error == .responseTooLarge)
  #expect(try ServiceIPC.runCommand("window.focus.cycle-stack", includeOutput: true, at: endpoint)
    .error == .invalidRequest)
}
