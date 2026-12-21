import Foundation
@testable import ServiceIPC
import Testing

@Test @MainActor func `position queries return singletons without registering runs`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let displays = ServiceIPC.DisplayList(displays: [
    .init(id: 1, uuid: nil, frame: .init(x: 0, y: 0, width: 200, height: 100)),
  ])
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: "Main", displayID: 1, displayUUID: nil, currentSpaceID: 2, spaces: [
      .init(id: 2, uuid: nil, type: 0, desktopNumber: 1, isFullscreen: false, isVisible: true),
    ]),
  ])
  let windows = pointerWindows()
  let server = try ServiceIPC.Server(at: endpoint, displayPosition: { position throws(ServiceIPC.Failure) in
    guard position == .north || position == .mouse else { throw .queryTargetNotFound }

    return displays
  }, spaceMouse: { spaces }, windowMouse: { windows }, status: {
    .init(serviceVersion: "fixture", configuration: .loaded, hasSnapshot: true)
  })
  defer { server.stop() }

  let north = try ServiceIPC.displayPosition(.north, at: endpoint)
  let displayMouse = try ServiceIPC.displayPosition(.mouse, at: endpoint)
  let spaceMouse = try ServiceIPC.spaceMouse(at: endpoint)
  let windowMouse = try ServiceIPC.windowMouse(at: endpoint)
  #expect(north.displayList == displays)
  #expect(displayMouse.displayList == displays)
  #expect(spaceMouse.spaceList == spaces)
  #expect(windowMouse.windowList == windows)
  #expect(try ServiceIPC.displayPosition(.west, at: endpoint).error == .queryTargetNotFound)
  for reply in [north, displayMouse, spaceMouse, windowMouse] {
    #expect(reply.run == nil)
    #expect(try ServiceIPC.runStatus(#require(reply.requestID), at: endpoint).error == .runNotFound)
  }

  let invalid: [(String, [String: Any])] = [
    ("display.position", [:]), ("display.position", ["selector": "first"]),
    ("display.position", ["selector": NSNull()]), ("display.position", ["selector": "east", "displayID": 1]),
    ("space.mouse", ["selector": "mouse"]), ("window.mouse", ["windowID": "wrong type"]),
  ]
  for (method, fields) in invalid {
    let reply = try selectorWireReply(method, version: ServiceIPC.protocolVersion, fields: fields, at: endpoint)
    #expect(reply.error == .invalidRequest)
  }
}

private func pointerWindows() -> ServiceIPC.WindowList {
  ServiceIPC.WindowList(windows: [
    .init(
      id: 3,
      pid: 42,
      app: "Fixture",
      bundleID: nil,
      layer: 0,
      isOnScreen: true,
      frame: .init(x: 0, y: 0, width: 100, height: 100),
      spaceIDs: [2],
    ),
  ], focusedWindowID: nil)
}

@Test @MainActor func `window mouse rejects an unfiltered peer response`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) {
    .init(requestID: $0.requestID, windowList: .init(windows: [], focusedWindowID: nil))
  }
  defer { peer.cancel() }

  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.windowMouse(at: endpoint) }
}
