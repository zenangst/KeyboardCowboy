import Foundation
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test @MainActor func `index queries route to their callbacks without registering runs`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let displays = ServiceIPC.DisplayList(displays: [
    .init(id: 57, uuid: nil, frame: .init(x: 0, y: 0, width: 640, height: 480)),
  ])
  let space = ServiceIPC.SpaceList.Row(
    id: .max, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: true,
  )
  let spaces = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: "Fixture", displayID: 57, displayUUID: nil, currentSpaceID: space.id, spaces: [space]),
  ])
  let server = try ServiceIPC.Server(at: endpoint, displayAtIndex: { index throws(ServiceIPC.Failure) in
    guard index == 1 else { throw .queryTargetNotFound }

    return displays
  }, spaceAtIndex: { index throws(ServiceIPC.Failure) in
    guard index == .max else { throw .queryOrderUnavailable }

    return spaces
  }, status: { status })
  defer { server.stop() }

  let displayReply = try ServiceIPC.displayAtIndex(1, at: endpoint)
  let spaceReply = try ServiceIPC.spaceAtIndex(.max, at: endpoint)
  #expect(displayReply.displayList == displays)
  #expect(spaceReply.spaceList == spaces)
  for reply in [displayReply, spaceReply] {
    #expect(reply.run == nil)
    #expect(try ServiceIPC.runStatus(#require(reply.requestID), at: endpoint).error == .runNotFound)
  }
  #expect(try ServiceIPC.displayAtIndex(2, at: endpoint).error == .queryTargetNotFound)
  #expect(try ServiceIPC.spaceAtIndex(2, at: endpoint).error == .queryOrderUnavailable)
}

@Test(arguments: ["display.at-index", "space.at-index"])
@MainActor
func `index queries require only A positive U int 32 index`(method: String) throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try ServiceIPC.displayAtIndex(0, at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try ServiceIPC.spaceAtIndex(0, at: endpoint) }

  let server = try ServiceIPC.Server(at: endpoint, displayAtIndex: { _ in
    Issue.record("Malformed request invoked the display index query")
    return .init(displays: [])
  }, spaceAtIndex: { _ in
    Issue.record("Malformed request invoked the Space index query")
    return .init(groups: [])
  }, status: { status })
  defer { server.stop() }

  let version = ServiceIPC.protocolVersion
  for fields: [String: Any] in [
    [:], ["index": 0], ["index": -1], ["index": UInt64(UInt32.max) + 1],
    ["index": NSNull()], ["index": "1"], ["index": true], ["index": 1.5],
    ["displayID": 1], ["index": 1, "displayID": 2], ["index": 1, "spaceID": NSNull()],
    ["index": 1, "windowID": "wrong type"], ["index": 1, "windowScope": "all"],
    ["index": 1, "fields": ["id"]], ["index": 1, "runID": UUID().uuidString], ["index": 1, "unexpected": 2],
  ] {
    #expect(try selectorWireReply(method, version: version, fields: fields, at: endpoint).error == .invalidRequest)
  }
  let mismatch = try selectorWireReply(method, version: version + 1, fields: ["index": 1], at: endpoint)
  #expect(mismatch.error == .protocolMismatch)
}

@Test @MainActor func `index queries require explicit host callbacks`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(
    at: endpoint, listDisplays: { .init(displays: []) }, listSpaces: { .init(groups: []) },
    status: { status },
  )
  defer { server.stop() }

  #expect(try ServiceIPC.displayAtIndex(1, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceAtIndex(1, at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `older service refuses index queries without fallback`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    switch request.method {
    case "display.at-index": #expect(request.index == 7)
    case "space.at-index": #expect(request.index == 9)
    default: Issue.record("Unexpected method: \(request.method)")
    }
    return .failed(.unsupportedMethod, requestID: request.requestID)
  }
  defer { peer.cancel() }

  #expect(try ServiceIPC.displayAtIndex(7, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceAtIndex(9, at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `index queries reject wrong and mixed response payloads`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let displays = ServiceIPC.DisplayList(displays: [
    .init(id: 1, uuid: nil, frame: .init(x: 0, y: 0, width: 640, height: 480)),
  ])
  let peer = try testPeer(at: endpoint) { request in
    .init(
      requestID: request.requestID, displayList: displays,
      error: request.method == "display.at-index" ? .queryOrderUnavailable : nil,
    )
  }
  defer { peer.cancel() }

  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.displayAtIndex(1, at: endpoint) }
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.spaceAtIndex(1, at: endpoint) }
}

@Test @MainActor func `index queries reject invalid host and peer inventory shapes`() throws {
  let hostEndpoint = temporaryEndpoint()
  let peerEndpoint = temporaryEndpoint()
  defer {
    try? FileManager.default.removeItem(at: hostEndpoint.directory)
    try? FileManager.default.removeItem(at: peerEndpoint.directory)
  }

  let multipleDisplays = ServiceIPC.DisplayList(displays: [display(1), display(2)])
  let displayLists: [ServiceIPC.DisplayList] = [
    .init(displays: []), multipleDisplays, .init(displays: [display(0)]),
  ]
  let multipleGroups = ServiceIPC.SpaceList(groups: [spaceGroup(1, 1), spaceGroup(2, 2)])
  let spaceLists: [ServiceIPC.SpaceList] = [
    .init(groups: []), multipleGroups, .init(groups: [spaceGroup(1)]),
    .init(groups: [spaceGroup(1, 1, 2)]), .init(groups: [spaceGroup(1, 0)]),
  ]
  let server = try ServiceIPC.Server(
    at: hostEndpoint, listDisplays: { multipleDisplays }, listSpaces: { multipleGroups },
    displayAtIndex: { displayLists[Int($0) - 1] }, spaceAtIndex: { spaceLists[Int($0) - 1] },
    status: { status },
  )
  defer { server.stop() }
  let peer = try testPeer(at: peerEndpoint) { request in
    guard let index = request.index else { return .failed(.invalidRequest, requestID: request.requestID) }

    let offset = Int(index) - 1
    switch request.method {
    case "display.at-index": return .init(requestID: request.requestID, displayList: displayLists[offset])
    case "space.at-index": return .init(requestID: request.requestID, spaceList: spaceLists[offset])
    default: return .failed(.unsupportedMethod, requestID: request.requestID)
    }
  }
  defer { peer.cancel() }

  for offset in displayLists.indices {
    let index = UInt32(offset + 1)
    #expect(try ServiceIPC.displayAtIndex(index, at: hostEndpoint).error == .invalidResponse)
    #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.displayAtIndex(index, at: peerEndpoint) }
  }
  for offset in spaceLists.indices {
    let index = UInt32(offset + 1)
    #expect(try ServiceIPC.spaceAtIndex(index, at: hostEndpoint).error == .invalidResponse)
    #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.spaceAtIndex(index, at: peerEndpoint) }
  }
  #expect(try ServiceIPC.displayList(at: hostEndpoint).displayList == multipleDisplays)
  #expect(try ServiceIPC.spaceList(at: hostEndpoint).spaceList == multipleGroups)
}

private func display(_ id: UInt32) -> ServiceIPC.DisplayList.Row {
  .init(id: id, uuid: nil, frame: .init(x: 0, y: 0, width: 640, height: 480))
}

private func spaceGroup(_ displayID: UInt32, _ ids: UInt64...) -> ServiceIPC.SpaceList.Group {
  .init(
    displayIdentifier: "Fixture \(displayID)", displayID: displayID, displayUUID: nil, currentSpaceID: nil,
    spaces: ids.map {
      .init(id: $0, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil)
    },
  )
}

@Test @MainActor func `index queries use bounded inventory frames`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  func spaces(identifierLength: Int) -> ServiceIPC.SpaceList {
    .init(groups: [
      .init(
        displayIdentifier: String(repeating: "a", count: identifierLength), displayID: 1, displayUUID: nil,
        currentSpaceID: 1, spaces: [
          .init(id: 1, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: true),
        ],
      ),
    ])
  }
  let limit = ServiceIPC.Method.spaceList.responseLimit
  let large = spaces(identifierLength: ServiceIPC.Socket.defaultFrameLimit)
  let oversized = spaces(identifierLength: limit)
  let server = try ServiceIPC.Server(
    at: endpoint,
    spaceAtIndex: { index in index == 1 ? large : oversized },
    status: { status },
  )
  defer { server.stop() }

  #expect(ServiceIPC.Method.displayAtIndex.responseLimit == ServiceIPC.Method.displayList.responseLimit)
  #expect(try ServiceIPC.spaceAtIndex(1, at: endpoint).spaceList == large)
  #expect(try ServiceIPC.spaceAtIndex(2, at: endpoint).error == .responseTooLarge)
}
