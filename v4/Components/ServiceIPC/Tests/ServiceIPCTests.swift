import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test(arguments: ["everyone allow list", "everyone deny list"])
func rejectsSocketDirectoriesWithExtendedACLs(_ entry: String) throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  try endpoint.validateDirectory(create: true)
  let chmod = Process()
  chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
  chmod.arguments = ["+a", entry, endpoint.directory.path]
  try chmod.run()
  chmod.waitUntilExit()
  try #require(chmod.terminationStatus == 0)
  #expect(throws: ServiceIPC.Failure.accessDenied) {
    try endpoint.validateDirectory(create: false)
  }
}

@Test func oversizedRequestFailsBeforeConnectingToAnOfflineService() {
  let endpoint = temporaryEndpoint()
  let oversized = String(repeating: "x", count: ServiceIPC.Socket.defaultFrameLimit + 1)
  #expect(throws: ServiceIPC.Failure.invalidRequest) {
    try ServiceIPC.runWorkflow(oversized, at: endpoint)
  }
}

// Keep blocking IPC clients off the cooperative pool used by the server callbacks.
@Test @MainActor func exchangesStatusAndRejectsUnknownRequests() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint) { status }
  defer { server.stop() }

  let response = try ServiceIPC.status(at: endpoint)
  #expect(response.protocolVersion == ServiceIPC.protocolVersion)
  #expect(response.requestID != nil)
  #expect(response.status == status)
  #expect(response.workflowList == nil)
  #expect(response.error == nil)
  #expect(try ServiceIPC.workflowList(at: endpoint).error == .noConfigurationSnapshot)
  #expect(try ServiceIPC.commandList(at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.windowList(.visible, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.displayList(at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceList(at: endpoint).error == .unsupportedMethod)

  for (version, method, error) in [
    (ServiceIPC.protocolVersion + 1, "status", ServiceIPC.Failure.protocolMismatch),
    (ServiceIPC.protocolVersion, "workflow.run", ServiceIPC.Failure.unsupportedMethod),
  ] {
    let descriptor = try ServiceIPC.Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try ServiceIPC.Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    let request = ServiceIPC.Request(protocolVersion: version, requestID: UUID(), method: method)
    try ServiceIPC.Socket.send(request, to: descriptor, deadline: deadline)
    let bytes = try ServiceIPC.Socket.receive(descriptor, deadline: deadline)
    let reply = try JSONDecoder().decode(ServiceIPC.Response.self, from: bytes)
    #expect(reply.requestID == request.requestID)
    #expect(reply.status == nil)
    #expect(reply.error == error)
  }

  #expect(throws: ServiceIPC.Failure.self) {
    try ServiceIPC.Server(at: endpoint) { status }
  }
  #expect(try ServiceIPC.status(at: endpoint).status == status)
}

@Test @MainActor func exchangesWindowQueriesAndLargeWindowLists() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let rows = (1 ... 250).map { index in
    ServiceIPC.WindowList.Row(
      id: UInt32(index), pid: 42, app: "Fixture", bundleID: "com.example.fixture", layer: 0, isOnScreen: index == 1,
      frame: .init(x: -40, y: 0, width: 500, height: 300), spaceIDs: [index == 1 ? 4 : 5],
    )
  }
  let all = ServiceIPC.WindowList(windows: rows, focusedWindowID: 1)
  let focused = ServiceIPC.WindowList(windows: [rows[0]], focusedWindowID: 1)
  #expect(try JSONEncoder().encode(all).count > ServiceIPC.Socket.defaultFrameLimit)
  let server = try ServiceIPC.Server(at: endpoint, listWindows: { scope in
    switch scope {
    case .all: all
    case .focused: focused
    case .visible: .init(windows: [], focusedWindowID: nil)
    }
  }) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.windowList(.all, at: endpoint).windowList == all)
  #expect(try ServiceIPC.windowList(.focused, at: endpoint).windowList == focused)
  #expect(try ServiceIPC.windowList(.visible, at: endpoint).windowList?.windows == [])
}

@Test @MainActor func rejectsUnexpectedArgumentsOnReadOnlyRequests() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint) { status }
  defer { server.stop() }

  let requests = [
    ServiceIPC.Request(
      protocolVersion: ServiceIPC.protocolVersion, requestID: UUID(), method: "status", workflowID: "workflow",
    ),
    ServiceIPC.Request(
      protocolVersion: ServiceIPC.protocolVersion, requestID: UUID(), method: "workflow.list", commandID: "window.fill",
    ),
    ServiceIPC.Request(
      protocolVersion: ServiceIPC.protocolVersion, requestID: UUID(), method: "command.list",
      commandArgument: "unexpected",
    ),
  ]
  for request in requests {
    let descriptor = try ServiceIPC.Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try ServiceIPC.Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    try ServiceIPC.Socket.send(request, to: descriptor, deadline: deadline)
    let bytes = try ServiceIPC.Socket.receive(descriptor, deadline: deadline)
    let response = try JSONDecoder().decode(ServiceIPC.Response.self, from: bytes)
    #expect(response.requestID == request.requestID)
    #expect(response.error == .invalidRequest)
  }
}

@Test(arguments: ["display.list", "space.list"])
@MainActor
func inventoryQueriesRejectUnexpectedArguments(_ method: String) throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, listDisplays: {
    Issue.record("Invalid request invoked the display query")
    return .init(displays: [])
  }, listSpaces: {
    Issue.record("Invalid request invoked the Space query")
    return .init(groups: [])
  }) { status }
  defer { server.stop() }

  let id = UUID()
  let version = ServiceIPC.protocolVersion
  let requests = [
    ServiceIPC.Request(protocolVersion: version, requestID: id, method: method, workflowID: "workflow"),
    ServiceIPC.Request(protocolVersion: version, requestID: id, method: method, commandID: "window.fill"),
    ServiceIPC.Request(protocolVersion: version, requestID: id, method: method, commandArgument: "argument"),
    ServiceIPC.Request(protocolVersion: version, requestID: id, method: method, applicationBundleID: "com.example.app"),
    ServiceIPC.Request(protocolVersion: version, requestID: id, method: method, windowScope: .all),
    ServiceIPC.Request(protocolVersion: version, requestID: id, method: method, runID: UUID()),
  ]
  for request in requests {
    let descriptor = try ServiceIPC.Socket.open()
    defer { close(descriptor) }
    let deadline = DispatchTime.now() + .seconds(2)
    try ServiceIPC.Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
    try ServiceIPC.Socket.send(request, to: descriptor, deadline: deadline)
    let bytes = try ServiceIPC.Socket.receive(descriptor, deadline: deadline)
    let response = try JSONDecoder().decode(ServiceIPC.Response.self, from: bytes)
    #expect(response.requestID == id)
    #expect(response.error == .invalidRequest)
  }
}

@Test @MainActor func exchangesDisplayAndSpaceListsWithoutRegisteringRuns() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let uuid = UUID()
  let displays = ServiceIPC.DisplayList(displays: [
    .init(id: 42, uuid: uuid, frame: .init(x: -640, y: 12, width: 640, height: 480)),
  ])
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: uuid.uuidString, displayID: 42, displayUUID: uuid, currentSpaceID: .max, spaces: [
      .init(id: .max, uuid: uuid, type: 4, desktopNumber: 2, isFullscreen: true, isVisible: true),
    ]),
    .init(displayIdentifier: "unmatched", displayID: nil, displayUUID: nil, currentSpaceID: nil, spaces: [
      .init(id: 1, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil),
    ]),
  ])
  let server = try ServiceIPC.Server(at: endpoint, listDisplays: { displays }, listSpaces: { spaces }) { status }
  defer { server.stop() }

  let displayReply = try ServiceIPC.displayList(at: endpoint)
  #expect(displayReply.displayList == displays)
  #expect(displayReply.spaceList == nil)
  let spaceReply = try ServiceIPC.spaceList(at: endpoint)
  #expect(spaceReply.spaceList == spaces)
  #expect(spaceReply.displayList == nil)
  for response in [displayReply, spaceReply] {
    #expect(response.run == nil)
    #expect(try ServiceIPC.runStatus(try #require(response.requestID), at: endpoint).error == .runNotFound)
  }
}

@Test @MainActor func displayAndSpaceQueriesReturnTypedFailures() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, listDisplays: { () throws(ServiceIPC.Failure) in
    throw .displayQueryFailed
  }, listSpaces: { () throws(ServiceIPC.Failure) in
    throw .spaceQueryUnavailable
  }) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.displayList(at: endpoint).error == .displayQueryFailed)
  #expect(try ServiceIPC.spaceList(at: endpoint).error == .spaceQueryUnavailable)
}

@Test @MainActor func inventoryQueriesUseBoundedListFrames() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let row = ServiceIPC.DisplayList.Row(id: 1, uuid: UUID(), frame: .init(x: 0, y: 0, width: 640, height: 480))
  let displays = ServiceIPC.DisplayList(displays: Array(repeating: row, count: 100))
  #expect(try JSONEncoder().encode(displays).count > ServiceIPC.Socket.defaultFrameLimit)
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(
      displayIdentifier: String(repeating: "x", count: ServiceIPC.Method.spaceList.responseLimit),
      displayID: nil, displayUUID: nil, currentSpaceID: nil, spaces: [],
    ),
  ])
  let server = try ServiceIPC.Server(at: endpoint, listDisplays: { displays }, listSpaces: { spaces }) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.displayList(at: endpoint).displayList == displays)
  #expect(try ServiceIPC.spaceList(at: endpoint).error == .responseTooLarge)
}

@Test @MainActor func rejectsMismatchedInventoryRepliesAndAcceptsLegacyStatus() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    switch request.method {
    case "display.list":
      .init(requestID: request.requestID, spaceList: .init(groups: []))
    case "space.list":
      .init(requestID: request.requestID, spaceList: .init(groups: []), error: .spaceQueryUnavailable)
    case "workflow.list":
      .init(
        requestID: request.requestID, workflowList: .init(workflows: [], isStale: false),
        displayList: .init(displays: []),
      )
    case "status":
      .init(requestID: request.requestID, status: status)
    default:
      .failed(.unsupportedMethod, requestID: request.requestID)
    }
  }
  defer { peer.cancel() }

  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.displayList(at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.spaceList(at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.workflowList(at: endpoint) }
  let response = try ServiceIPC.status(at: endpoint)
  #expect(response.status == status)
  #expect(response.displayList == nil)
  #expect(response.spaceList == nil)
}

@Test @MainActor func exchangesWorkflowListsLargerThanTheStatusFrame() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let rows = (0 ..< 100).reversed().map { index in
    ServiceIPC.WorkflowList.Row(
      configurationID: "config", groupID: "group", id: "\(index)", name: "Workflow \(index)", isEnabled: index != 0,
    )
  }
  let list = ServiceIPC.WorkflowList(workflows: rows, isStale: true)
  #expect(try JSONEncoder().encode(list).count > ServiceIPC.Socket.defaultFrameLimit)
  let server = try ServiceIPC.Server(at: endpoint, workflowList: { list }) { status }
  defer { server.stop() }

  let response = try ServiceIPC.workflowList(at: endpoint)
  #expect(response.requestID != nil)
  #expect(response.workflowList == list)
  #expect(response.status == nil)
  #expect(response.error == nil)
}

@Test @MainActor func oversizedWorkflowListReturnsAnExplicitError() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let row = ServiceIPC.WorkflowList.Row(
    configurationID: "config", groupID: "group", id: "workflow",
    name: String(repeating: "a", count: ServiceIPC.Method.workflowList.responseLimit), isEnabled: true,
  )
  let list = ServiceIPC.WorkflowList(workflows: [row], isStale: false)
  let server = try ServiceIPC.Server(at: endpoint, workflowList: { list }) { status }
  defer { server.stop() }
  #expect(try ServiceIPC.workflowList(at: endpoint).error == .responseTooLarge)
  #expect(try ServiceIPC.status(at: endpoint).status == status)
}

@Test @MainActor func runsOnlyWithAWorkflowIDAndReturnsTypedCompletion() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, runWorkflow: { id async throws(ServiceIPC.Failure) in
    switch id {
    case "change": return .succeeded
    case "no-change": return .noOp
    default: throw .workflowNotFound
    }
  }) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.runWorkflow("change", at: endpoint).workflowRun == .succeeded)
  #expect(try ServiceIPC.runWorkflow("no-change", at: endpoint).workflowRun == .noOp)
  #expect(try ServiceIPC.runWorkflow("missing", at: endpoint).error == .workflowNotFound)
  #expect(try ServiceIPC.runWorkflow("", at: endpoint).error == .invalidRequest)
  #expect(try ServiceIPC.status(at: endpoint).status == status)
}

@Test func missingAndNonPrivateDirectoriesAreRejected() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  #expect(throws: ServiceIPC.Failure.unavailable) {
    try ServiceIPC.status(at: endpoint)
  }
  try FileManager.default.createDirectory(at: endpoint.directory, withIntermediateDirectories: false)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: endpoint.directory.path)
  #expect(throws: ServiceIPC.Failure.accessDenied) {
    try ServiceIPC.status(at: endpoint)
  }
  #expect(throws: ServiceIPC.Failure.accessDenied) {
    try ServiceIPC.Server(at: endpoint) { status }
  }
}

@Test @MainActor func listsAndRunsOnlyAllowlistedCommands() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(
    at: endpoint,
    runCommand: { id, argument, bundleID, _ async throws(ServiceIPC.Failure) in
      switch id {
      case .nextWindowInSpace: return .init(.noOp)
      case .previousWindowInSpace: throw .commandFailed
      case .lastFocusedWindow: return .init(argument == "--across-spaces" ? .succeeded : .noOp)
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
  ) { status }
  defer { server.stop() }

  let id = "window.focus.cycle-stack"
  let next = "window.focus.next-in-space"
  let previous = "window.focus.previous-in-space"
  let last = "window.focus.last"
  let previousInStack = "window.focus.previous-in-stack"
  let fill = "window.fill"
  let center = "window.center"
  let listed = try #require(try ServiceIPC.commandList(at: endpoint).commandList)
  #expect(listed == ServiceIPC.CommandID.allCases.map(\.rawValue))
  #expect(Array(listed.prefix(7)) == [id, next, previous, last, previousInStack, fill, center])
  #expect([
    "window.focus.left",
    "window.tile.top-left",
    "window.arrange.quarters",
    "window.move.next-display",
    "window.tidy",
    "window.fill-all",
    "window.minimize-all"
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
  #expect(try ServiceIPC.runCommand(fill, applicationBundleID: "com.example.fixture", at: endpoint)
    .error == .invalidRequest)
  #expect(try ServiceIPC.runCommand(fill, argument: "unexpected", at: endpoint).error == .invalidRequest)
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

@Test @MainActor func malformedApplicationTargetRequestsNeverDispatch() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let dispatches = OSAllocatedUnfairLock(initialState: 0)
  let server = try ServiceIPC.Server(at: endpoint, runCommand: { _, _, _, _ in
    dispatches.withLock { $0 += 1 }
    return .init(.succeeded)
  }) { status }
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

@Test func refusesToReplaceAnOrdinaryFileAtTheSocketPath() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  try endpoint.validateDirectory(create: true)
  let marker = Data("keep me".utf8)
  try marker.write(to: endpoint.socket)
  #expect(throws: ServiceIPC.Failure.accessDenied) {
    try ServiceIPC.Server(at: endpoint) { status }
  }
  #expect(try Data(contentsOf: endpoint.socket) == marker)
}

@Test @MainActor func outputRequestsAreShortcutOnlyAndUseABoundedResponse() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let text = String(repeating: "x", count: ServiceIPC.Socket.defaultFrameLimit + 1)
  let server = try ServiceIPC.Server(at: endpoint, runCommand: { _, argument, _, _ throws(ServiceIPC.Failure) in
    switch argument {
    case "over": .init(
        .succeeded,
        output: String(repeating: "x", count: ServiceIPC.Method.commandRunWithOutput.responseLimit)
      )
    default: .init(.succeeded, output: text)
    }
  }) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "any", at: endpoint).commandOutput == nil)
  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "any", includeOutput: true, at: endpoint)
    .commandOutput == text)
  #expect(try ServiceIPC.runCommand("shortcut.run", argument: "over", includeOutput: true, at: endpoint)
    .error == .responseTooLarge)
  #expect(try ServiceIPC.runCommand("window.focus.cycle-stack", includeOutput: true, at: endpoint)
    .error == .invalidRequest)
}

func temporaryEndpoint() -> ServiceIPC.Endpoint {
  // Use the OS's short per-user temp path; sockaddr_un has a 104-byte limit.
  let name = "kc-" + UUID().uuidString.prefix(12)
  return ServiceIPC.Endpoint(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: String(name)))
}
