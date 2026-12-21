import Foundation
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test @MainActor func `ordered queries return singletons and failures without registering runs`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let displays = ServiceIPC.DisplayList(displays: [display(57)])
  let spaces = ServiceIPC.SpaceList(groups: [spaceGroup(.max)])
  let server = try ServiceIPC.Server(at: endpoint, displayOrdered: { selector throws(ServiceIPC.Failure) in
    switch selector {
    case .first: displays
    case .last: throw .queryOrderUnavailable
    case .prev: throw .queryCurrentUnavailable
    case .next: throw .queryTargetNotFound
    }
  }, spaceOrdered: { selector throws(ServiceIPC.Failure) in
    guard selector == .last else { throw .queryTargetNotFound }

    return spaces
  }, status: { status })
  defer { server.stop() }

  let displayReply = try ServiceIPC.displayOrdered(.first, at: endpoint)
  let spaceReply = try ServiceIPC.spaceOrdered(.last, at: endpoint)
  #expect(displayReply.displayList == displays)
  #expect(spaceReply.spaceList == spaces)
  for reply in [displayReply, spaceReply] {
    #expect(reply.run == nil)
    #expect(try ServiceIPC.runStatus(#require(reply.requestID), at: endpoint).error == .runNotFound)
  }
  #expect(try ServiceIPC.displayOrdered(.last, at: endpoint).error == .queryOrderUnavailable)
  #expect(try ServiceIPC.displayOrdered(.prev, at: endpoint).error == .queryCurrentUnavailable)
  #expect(try ServiceIPC.displayOrdered(.next, at: endpoint).error == .queryTargetNotFound)
  #expect(try ServiceIPC.spaceOrdered(.prev, at: endpoint).error == .queryTargetNotFound)
  #expect(!ServiceIPC.OrderedSelector.first.requiresCurrent)
  #expect(!ServiceIPC.OrderedSelector.last.requiresCurrent)
  #expect(ServiceIPC.OrderedSelector.prev.requiresCurrent)
  #expect(ServiceIPC.OrderedSelector.next.requiresCurrent)
}

@Test(arguments: ["display.ordered", "space.ordered"])
@MainActor
func `ordered queries require exactly one known selector`(method: String) throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, displayOrdered: { _ in
    Issue.record("Malformed request invoked the ordered display query")
    return .init(displays: [])
  }, spaceOrdered: { _ in
    Issue.record("Malformed request invoked the ordered Space query")
    return .init(groups: [])
  }, status: { status })
  defer { server.stop() }

  let version = ServiceIPC.protocolVersion
  for fields: [String: Any] in [
    [:], ["selector": "previous"], ["selector": "FIRST"], ["selector": NSNull()],
    ["selector": 1], ["selector": true], ["selector": ["first"]], ["selector": ["name": "first"]],
    ["selector": "first", "index": 1], ["selector": "last", "displayID": NSNull()],
    ["selector": "prev", "windowID": "wrong type"], ["selector": "next", "runID": UUID().uuidString],
    ["selector": "next", "wrap": true],
  ] {
    #expect(try selectorWireReply(method, version: version, fields: fields, at: endpoint).error == .invalidRequest)
  }
  let mismatch = try selectorWireReply(method, version: version + 1, fields: ["selector": "first"], at: endpoint)
  #expect(mismatch.error == .protocolMismatch)
}

@Test @MainActor func `older service rejects ordered selectors without fallback`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testWirePeer(at: endpoint) { bytes in
    let fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(Set(fields.keys) == ["protocolVersion", "requestID", "method", "selector"])
    let request = try JSONDecoder().decode(ServiceIPC.Request.self, from: bytes)
    #expect(request.protocolVersion == ServiceIPC.protocolVersion)
    switch request.method {
    case "display.ordered": #expect(fields["selector"] as? String == "first")
    case "space.ordered": #expect(fields["selector"] as? String == "next")
    default: Issue.record("Unexpected method: \(request.method)")
    }
    return .failed(.unsupportedMethod, requestID: request.requestID)
  }
  defer { peer.cancel() }

  #expect(try ServiceIPC.displayOrdered(.first, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceOrdered(.next, at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `ordered queries require explicit host callbacks`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(
    at: endpoint, listDisplays: { .init(displays: []) }, listSpaces: { .init(groups: []) },
    displayAtIndex: { _ in .init(displays: []) }, spaceAtIndex: { _ in .init(groups: []) },
    status: { status },
  )
  defer { server.stop() }

  #expect(try ServiceIPC.displayOrdered(.first, at: endpoint).error == .unsupportedMethod)
  #expect(try ServiceIPC.spaceOrdered(.first, at: endpoint).error == .unsupportedMethod)
}

@Test(arguments: [
  ServiceIPC.DisplayList(displays: []),
  ServiceIPC.DisplayList(displays: [display(1), display(2)]),
  ServiceIPC.DisplayList(displays: [display(0)]),
])
@MainActor
func `ordered display queries reject invalid host and peer results`(displays: ServiceIPC.DisplayList) throws {
  let hostEndpoint = temporaryEndpoint()
  let peerEndpoint = temporaryEndpoint()
  defer {
    try? FileManager.default.removeItem(at: hostEndpoint.directory)
    try? FileManager.default.removeItem(at: peerEndpoint.directory)
  }
  let server = try ServiceIPC.Server(at: hostEndpoint, displayOrdered: { _ in displays }, status: { status })
  defer { server.stop() }
  let peer = try testPeer(at: peerEndpoint) { .init(requestID: $0.requestID, displayList: displays) }
  defer { peer.cancel() }

  #expect(try ServiceIPC.displayOrdered(.first, at: hostEndpoint).error == .invalidResponse)
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.displayOrdered(.first, at: peerEndpoint) }
}

@Test(arguments: [
  ServiceIPC.SpaceList(groups: []),
  ServiceIPC.SpaceList(groups: [spaceGroup(1), spaceGroup(2)]),
  ServiceIPC.SpaceList(groups: [spaceGroup()]),
  ServiceIPC.SpaceList(groups: [spaceGroup(1, 2)]),
  ServiceIPC.SpaceList(groups: [spaceGroup(0)]),
])
@MainActor
func `ordered space queries reject invalid host and peer results`(spaces: ServiceIPC.SpaceList) throws {
  let hostEndpoint = temporaryEndpoint()
  let peerEndpoint = temporaryEndpoint()
  defer {
    try? FileManager.default.removeItem(at: hostEndpoint.directory)
    try? FileManager.default.removeItem(at: peerEndpoint.directory)
  }
  let server = try ServiceIPC.Server(at: hostEndpoint, spaceOrdered: { _ in spaces }, status: { status })
  defer { server.stop() }
  let peer = try testPeer(at: peerEndpoint) { .init(requestID: $0.requestID, spaceList: spaces) }
  defer { peer.cancel() }

  #expect(try ServiceIPC.spaceOrdered(.last, at: hostEndpoint).error == .invalidResponse)
  #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.spaceOrdered(.last, at: peerEndpoint) }
}

private func display(_ id: UInt32) -> ServiceIPC.DisplayList.Row {
  .init(id: id, uuid: nil, frame: .init(x: 0, y: 0, width: 640, height: 480))
}

private func spaceGroup(_ ids: UInt64...) -> ServiceIPC.SpaceList.Group {
  .init(
    displayIdentifier: "Fixture", displayID: nil, displayUUID: nil, currentSpaceID: nil,
    spaces: ids.map {
      .init(id: $0, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil)
    },
  )
}
