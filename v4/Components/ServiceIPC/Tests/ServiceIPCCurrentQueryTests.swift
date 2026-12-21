import Foundation
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test @MainActor func `current queries return inventory envelopes without registering runs`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let frame = ServiceIPC.WindowList.Row.Frame(x: 0, y: 0, width: 640, height: 480)
  let displays = ServiceIPC.DisplayList(displays: [.init(id: 1, uuid: nil, frame: frame)])
  let space = ServiceIPC.SpaceList.Row(
    id: .max, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: true,
  )
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: "Fixture", displayID: 1, displayUUID: nil, currentSpaceID: space.id, spaces: [space]),
  ])
  let windows = ServiceIPC.WindowList(windows: [
    .init(
      id: 2,
      pid: 42,
      app: "Fixture",
      bundleID: nil,
      layer: 0,
      isOnScreen: true,
      frame: frame,
      spaceIDs: [space.id],
    ),
  ], focusedWindowID: 2)
  let server = try ServiceIPC.Server(
    at: endpoint, currentDisplay: { displays }, currentSpace: { spaces }, currentWindow: { windows },
    status: { status },
  )
  defer { server.stop() }

  let displayReply = try ServiceIPC.displayCurrent(at: endpoint)
  let spaceReply = try ServiceIPC.spaceCurrent(at: endpoint)
  let windowReply = try ServiceIPC.windowCurrent(at: endpoint)
  #expect(displayReply.displayList == displays)
  #expect(spaceReply.spaceList == spaces)
  #expect(windowReply.windowList == windows)
  for reply in [displayReply, spaceReply, windowReply] {
    #expect(reply.run == nil)
    #expect(try ServiceIPC.runStatus(#require(reply.requestID), at: endpoint).error == .runNotFound)
  }
}

@Test(arguments: ["display.current", "space.current", "window.current"])
@MainActor
func `current queries reject arguments`(method: String) throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, currentDisplay: { () throws(ServiceIPC.Failure) in
    Issue.record("Malformed request invoked the current display query")
    throw .queryCurrentUnavailable
  }, currentSpace: { () throws(ServiceIPC.Failure) in
    Issue.record("Malformed request invoked the current Space query")
    throw .queryCurrentUnavailable
  }, currentWindow: { () throws(ServiceIPC.Failure) in
    Issue.record("Malformed request invoked the current window query")
    throw .queryCurrentUnavailable
  }, status: { status })
  defer { server.stop() }

  let version = ServiceIPC.protocolVersion
  let arguments: [String: Any] = [
    "workflowID": "workflow", "commandID": "window.fill", "commandArgument": "arg",
    "applicationBundleID": "com.example.app", "windowScope": "all", "runID": UUID().uuidString,
    "displayID": 1, "spaceID": 2, "windowID": "wrong type",
    "query": ["displays": [:]], "fields": ["id"], "unexpected": true,
  ]
  for (name, value) in arguments {
    #expect(try selectorWireReply(method, version: version, fields: [name: value], at: endpoint)
      .error == .invalidRequest)
  }
  #expect(try selectorWireReply(method, version: version, fields: ["windowID": NSNull()], at: endpoint)
    .error == .invalidRequest)
  #expect(try selectorWireReply(method, version: version + 1, fields: [:], at: endpoint).error == .protocolMismatch)
}

@Test @MainActor func `current queries report unavailable state`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, currentDisplay: { () throws(ServiceIPC.Failure) in
    throw .queryCurrentUnavailable
  }, currentSpace: { () throws(ServiceIPC.Failure) in
    throw .queryCurrentUnavailable
  }, currentWindow: { () throws(ServiceIPC.Failure) in
    throw .queryCurrentUnavailable
  }, status: { status })
  defer { server.stop() }

  #expect(try ServiceIPC.displayCurrent(at: endpoint).error == .queryCurrentUnavailable)
  #expect(try ServiceIPC.spaceCurrent(at: endpoint).error == .queryCurrentUnavailable)
  #expect(try ServiceIPC.windowCurrent(at: endpoint).error == .queryCurrentUnavailable)
}

@Test @MainActor func `old peer refuses current queries without fallback`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    switch request.method {
    case "display.list": return .init(requestID: request.requestID, displayList: .init(displays: []))
    case "space.list": return .init(requestID: request.requestID, spaceList: .init(groups: []))
    case "window.list": return .init(requestID: request.requestID, windowList: .init(windows: [], focusedWindowID: nil))
    case "display.current", "space.current", "window.current":
      return .failed(.unsupportedMethod, requestID: request.requestID)
    default:
      Issue.record("Unexpected method: \(request.method)")
      return .failed(.unsupportedMethod, requestID: request.requestID)
    }
  }
  defer { peer.cancel() }

  #expect(try ServiceIPC.displayCurrent(at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceCurrent(at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.windowCurrent(at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `current queries require explicit host callbacks`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(
    at: endpoint, listWindows: { _ in .init(windows: [], focusedWindowID: nil) },
    listDisplays: { .init(displays: []) }, listSpaces: { .init(groups: []) },
    status: { status },
  )
  defer { server.stop() }

  #expect(try ServiceIPC.displayCurrent(at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceCurrent(at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.windowCurrent(at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `current queries reject wrong and mixed response payloads`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    .init(
      requestID: request.requestID, displayList: .init(displays: []),
      error: request.method == "display.current" ? .queryCurrentUnavailable : nil,
    )
  }
  defer { peer.cancel() }

  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.displayCurrent(at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.spaceCurrent(at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.windowCurrent(at: endpoint) }
}

@Test @MainActor func `current queries use bounded inventory frames`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let app = String(repeating: "a", count: ServiceIPC.Socket.defaultFrameLimit)
  let row = ServiceIPC.WindowList.Row(
    id: 1, pid: 42, app: app, bundleID: nil, layer: 0, isOnScreen: true,
    frame: .init(x: 0, y: 0, width: 640, height: 480), spaceIDs: nil,
  )
  let windows = ServiceIPC.WindowList(windows: [row], focusedWindowID: row.id)
  let displayIdentifier = String(repeating: "a", count: ServiceIPC.Method.spaceList.responseLimit)
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: displayIdentifier, displayID: 1, displayUUID: nil, currentSpaceID: nil, spaces: []),
  ])
  let server = try ServiceIPC.Server(
    at: endpoint,
    currentSpace: { spaces },
    currentWindow: { windows },
    status: { status },
  )
  defer { server.stop() }

  #expect(try ServiceIPC.windowCurrent(at: endpoint).windowList == windows)
  #expect(try ServiceIPC.spaceCurrent(at: endpoint).error == .responseTooLarge)
}
