import Darwin
import Dispatch
import Foundation
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test @MainActor func routesInventorySelectorsWithoutRegisteringRuns() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let display = ServiceIPC.DisplayList.Row(
    id: .max, uuid: UUID(), frame: .init(x: 0, y: 0, width: 640, height: 480),
  )
  let displays = ServiceIPC.DisplayList(displays: [display])
  let windowDisplays = ServiceIPC.DisplayList(displays: [
    .init(id: 1, uuid: UUID(), frame: .init(x: 640, y: 0, width: 640, height: 480)),
  ])
  let space = ServiceIPC.SpaceList.Row(
    id: .max, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil,
  )
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(
      displayIdentifier: "Fixture",
      displayID: display.id,
      displayUUID: nil,
      currentSpaceID: space.id,
      spaces: [space]
    ),
  ])
  let window = ServiceIPC.WindowList.Row(
    id: .max, pid: 42, app: "Fixture", bundleID: nil, layer: 0, isOnScreen: true,
    frame: .init(x: 0, y: 0, width: 500, height: 300), spaceIDs: [space.id],
  )
  let windows = ServiceIPC.WindowList(windows: [window], focusedWindowID: window.id)
  let emptyWindows = ServiceIPC.WindowList(windows: [], focusedWindowID: nil)
  let server = try ServiceIPC.Server(at: endpoint, queryDisplay: { id throws(ServiceIPC.Failure) in
    guard id == display.id else { throw .queryTargetNotFound }

    return displays
  }, querySpaces: { selector throws(ServiceIPC.Failure) in
    switch selector {
    case .id(space.id), .display(display.id): return spaces
    default: throw .queryTargetNotFound
    }
  }, queryWindows: { selector throws(ServiceIPC.Failure) in
    switch selector {
    case .id(window.id), .space(space.id): return windows
    case .display(display.id): return emptyWindows
    default: throw .queryMembershipUnavailable
    }
  }, queryDisplayOwner: { selector throws(ServiceIPC.Failure) in
    switch selector {
    case .space(space.id): return displays
    case .window(window.id): return windowDisplays
    case .space: throw .queryTargetNotFound
    case .window: throw .queryMembershipUnavailable
    }
  }, querySpacesForWindow: { id throws(ServiceIPC.Failure) in
    guard id == window.id else { throw .queryTargetNotFound }

    return spaces
  }) { status }
  defer { server.stop() }

  let displayReply = try ServiceIPC.displayGet(display.id, at: endpoint)
  let spaceReply = try ServiceIPC.spaceGet(space.id, at: endpoint)
  let spacesOnDisplay = try ServiceIPC.spaceList(onDisplay: display.id, at: endpoint)
  let windowReply = try ServiceIPC.windowGet(window.id, at: endpoint)
  let windowsOnDisplay = try ServiceIPC.windowList(onDisplay: display.id, at: endpoint)
  let windowsOnSpace = try ServiceIPC.windowList(onSpace: space.id, at: endpoint)
  let displaysOnSpace = try ServiceIPC.displayList(onSpace: space.id, at: endpoint)
  let displaysOnWindow = try ServiceIPC.displayList(onWindow: window.id, at: endpoint)
  let spacesForWindow = try ServiceIPC.spaceList(forWindow: window.id, at: endpoint)
  #expect(displayReply.displayList == displays)
  #expect(spaceReply.spaceList == spaces)
  #expect(spacesOnDisplay.spaceList == spaces)
  #expect(windowReply.windowList == windows)
  #expect(windowsOnDisplay.windowList == emptyWindows)
  #expect(windowsOnSpace.windowList == windows)
  #expect(displaysOnSpace.displayList == displays)
  #expect(displaysOnWindow.displayList == windowDisplays)
  #expect(spacesForWindow.spaceList == spaces)
  for response in [
    displayReply, spaceReply, spacesOnDisplay, windowReply, windowsOnDisplay, windowsOnSpace,
    displaysOnSpace, displaysOnWindow, spacesForWindow,
  ] {
    #expect(response.run == nil)
    #expect(try ServiceIPC.runStatus(try #require(response.requestID), at: endpoint).error == .runNotFound)
  }
  #expect(try ServiceIPC.displayGet(1, at: endpoint).error == .queryTargetNotFound)
  #expect(try ServiceIPC.windowList(onSpace: 1, at: endpoint).error == .queryMembershipUnavailable)
  #expect(try ServiceIPC.displayList(onSpace: 1, at: endpoint).error == .queryTargetNotFound)
  #expect(try ServiceIPC.displayList(onWindow: 1, at: endpoint).error == .queryMembershipUnavailable)
  #expect(try ServiceIPC.spaceList(forWindow: 1, at: endpoint).error == .queryTargetNotFound)
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try ServiceIPC.spaceGet(0, at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try ServiceIPC.displayList(onSpace: 0, at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try ServiceIPC.displayList(onWindow: 0, at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try ServiceIPC.spaceList(forWindow: 0, at: endpoint) }
}

@Test(arguments: [
  ("display.get", "displayID", "spaceID"),
  ("display.list-on-space", "spaceID", "windowID"),
  ("display.list-on-window", "windowID", "spaceID"),
  ("space.get", "spaceID", "displayID"),
  ("space.list-on-display", "displayID", "spaceID"),
  ("space.list-for-window", "windowID", "displayID"),
  ("window.get", "windowID", "spaceID"),
  ("window.list-on-display", "displayID", "windowID"),
  ("window.list-on-space", "spaceID", "displayID"),
])
@MainActor
func rejectsMalformedInventorySelectors(method: String, selector: String, otherSelector: String) throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, queryDisplay: { _ in
    Issue.record("Invalid request invoked the display query")
    return .init(displays: [])
  }, querySpaces: { _ in
    Issue.record("Invalid request invoked the Space query")
    return .init(groups: [])
  }, queryWindows: { _ in
    Issue.record("Invalid request invoked the window query")
    return .init(windows: [], focusedWindowID: nil)
  }, queryDisplayOwner: { _ in
    Issue.record("Invalid request invoked the display owner query")
    return .init(displays: [])
  }, querySpacesForWindow: { _ in
    Issue.record("Invalid request invoked the window membership query")
    return .init(groups: [])
  }) { status }
  defer { server.stop() }

  let version = ServiceIPC.protocolVersion
  for fields: [String: Any] in [
    [:],
    [selector: 0],
    [selector: NSNull()],
    [otherSelector: 1],
    [selector: 1, otherSelector: 2],
    [selector: 1, otherSelector: NSNull()],
    [selector: 1, "workflowID": "workflow"],
    [selector: 1, "commandID": "window.fill"],
    [selector: 1, "commandArgument": "argument"],
    [selector: 1, "applicationBundleID": "com.example.app"],
    [selector: 1, "windowScope": "all"],
    [selector: 1, "runID": UUID().uuidString],
    [selector: 1, "unexpected": 2],
  ] {
    let reply = try selectorWireReply(method, version: version, fields: fields, at: endpoint)
    #expect(reply.error == .invalidRequest)
  }
  let mismatch = try selectorWireReply(method, version: version + 1, fields: [selector: 1], at: endpoint)
  #expect(mismatch.error == .protocolMismatch)
  let legacyList = try selectorWireReply(
    "window.list", version: version, fields: [selector: 1, "windowScope": "all"], at: endpoint,
  )
  #expect(legacyList.error == .invalidRequest)
}

@Test @MainActor func olderServiceRejectsSelectorsWithoutReturningItsUnfilteredLists() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  // Emulate a peer that knows the original inventory methods and ignores extra request fields.
  let peer = try testPeer(at: endpoint) { request in
    switch request.method {
    case "display.list": .init(requestID: request.requestID, displayList: .init(displays: []))
    case "space.list": .init(requestID: request.requestID, spaceList: .init(groups: []))
    case "window.list": .init(requestID: request.requestID, windowList: .init(windows: [], focusedWindowID: nil))
    default: .failed(.unsupportedMethod, requestID: request.requestID)
    }
  }
  defer { peer.cancel() }

  #expect(try ServiceIPC.displayList(at: endpoint).displayList != nil)
  #expect(try ServiceIPC.spaceList(at: endpoint).spaceList != nil)
  #expect(try ServiceIPC.windowList(.all, at: endpoint).windowList != nil)
  #expect(try ServiceIPC.displayGet(1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceGet(1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceList(onDisplay: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.windowGet(1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.windowList(onDisplay: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.windowList(onSpace: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.displayList(onSpace: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.displayList(onWindow: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceList(forWindow: 1, at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func reverseInventorySelectorsRequireExplicitHostCallbacks() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(
    at: endpoint, listDisplays: { .init(displays: []) }, listSpaces: { .init(groups: []) },
  ) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.displayList(at: endpoint).displayList != nil)
  #expect(try ServiceIPC.spaceList(at: endpoint).spaceList != nil)
  #expect(try ServiceIPC.displayList(onSpace: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.displayList(onWindow: 1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceList(forWindow: 1, at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func inventorySelectorsRejectMismatchedReplyPayloads() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    .init(requestID: request.requestID, displayList: .init(displays: []))
  }
  defer { peer.cancel() }

  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.windowList(onSpace: 1, at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.spaceList(forWindow: 1, at: endpoint) }
}

@Test @MainActor func inventorySelectorsUseBoundedListFrames() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let row = ServiceIPC.WindowList.Row(
    id: 1, pid: 42, app: "Fixture", bundleID: nil, layer: 0, isOnScreen: true,
    frame: .init(x: 0, y: 0, width: 500, height: 300), spaceIDs: [1],
  )
  let windows = ServiceIPC.WindowList(windows: Array(repeating: row, count: 100), focusedWindowID: nil)
  #expect(try JSONEncoder().encode(windows).count > ServiceIPC.Socket.defaultFrameLimit)
  let largeList = ServiceIPC.WindowList(windows: Array(repeating: row, count: 10000), focusedWindowID: nil)
  #expect(try JSONEncoder().encode(largeList).count > ServiceIPC.Method.windowList.responseLimit)
  let server = try ServiceIPC.Server(at: endpoint, queryWindows: { selector in
    selector == .space(1) ? windows : largeList
  }) { status }
  defer { server.stop() }

  #expect(try ServiceIPC.windowList(onSpace: 1, at: endpoint).windowList == windows)
  #expect(try ServiceIPC.windowList(onDisplay: 1, at: endpoint).error == .responseTooLarge)
}

func selectorWireReply(
  _ method: String, version: Int, fields: [String: Any], at endpoint: ServiceIPC.Endpoint,
) throws -> ServiceIPC.Response {
  let descriptor = try ServiceIPC.Socket.open()
  defer { close(descriptor) }
  let deadline = DispatchTime.now() + .seconds(2)
  let id = UUID()
  var request = fields
  request["protocolVersion"] = version
  request["requestID"] = id.uuidString
  request["method"] = method
  var frame = try JSONSerialization.data(withJSONObject: request)
  frame.append(0x0A)
  try ServiceIPC.Socket.connect(descriptor, to: endpoint.socket, deadline: deadline)
  try ServiceIPC.Socket.sendFrame(frame, to: descriptor, deadline: deadline)
  let bytes = try ServiceIPC.Socket.receive(descriptor, deadline: deadline)
  let reply = try JSONDecoder().decode(ServiceIPC.Response.self, from: bytes)
  #expect(reply.requestID == id)
  return reply
}
