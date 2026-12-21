import Foundation
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Test @MainActor func `projects window fields without changing legacy replies or registering runs`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let id = UInt32.max
  let title = "e\u{301} — 日本語\n\0"
  let fields: [ServiceIPC.WindowField] = [
    .title, .id, .frame, .spaceIDs, .alpha, .bundleID, .isMinimized, .pid, .canMove, .canResize,
  ]
  let details = ServiceIPC.WindowDetails(id: id, fields: [
    "title": .string(title),
    "id": .integer(Int64(id)),
    "frame": .frame(.init(x: -1.5, y: 2, width: 640, height: 480)),
    "spaceIDs": .spaceIDs([.max]),
    "alpha": .number(1),
    "bundleID": .null,
    "isMinimized": .bool(false),
    "pid": .integer(42),
    "canMove": .bool(false),
    "canResize": .null,
  ])
  let windows = ServiceIPC.WindowList(windows: [], focusedWindowID: nil)
  let server = try ServiceIPC.Server(
    at: endpoint, listWindows: { _ in windows }, queryWindows: { _ in windows },
    queryWindowDetails: { windowID, requestedFields throws(ServiceIPC.Failure) in
      guard windowID == id else { throw .queryTargetNotFound }

      #expect(requestedFields == fields)
      return details
    },
    status: { status },
  )
  defer { server.stop() }

  let reply = try ServiceIPC.windowDetails(id, fields: fields, at: endpoint)
  #expect(reply.windowDetails == details)
  guard case let .string(returnedTitle) = reply.windowDetails?.fields["title"] else {
    Issue.record("Missing projected title")
    return
  }

  #expect(returnedTitle.utf8.elementsEqual(title.utf8))
  #expect(reply.windowList == nil)
  #expect(reply.run == nil)
  #expect(try ServiceIPC.runStatus(#require(reply.requestID), at: endpoint).error == .runNotFound)
  #expect(try ServiceIPC.windowDetails(1, fields: [.title], at: endpoint).error == .queryTargetNotFound)

  for legacy in try [ServiceIPC.windowGet(id, at: endpoint), ServiceIPC.windowList(.all, at: endpoint)] {
    #expect(legacy.windowList == windows)
    let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
    #expect(Set(object.keys) == ["requestID", "protocolVersion", "windowList"])
  }
}

@Test @MainActor func `rejects invalid window details requests`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, queryWindowDetails: { id, _ in
    Issue.record("Invalid projection invoked the host")
    return .init(id: id, fields: [:])
  }, status: { status })
  defer { server.stop() }

  for (id, fields): (UInt32, [ServiceIPC.WindowField]) in [(0, [.title]), (1, []), (1, [.title, .title])] {
    #expect(throws: ServiceIPC.Failure.invalidRequest) {
      try ServiceIPC.windowDetails(id, fields: fields, at: endpoint)
    }
  }
  let version = ServiceIPC.protocolVersion
  for fields: [String: Any] in [
    ["windowID": 1],
    ["fields": ["title"]],
    ["windowID": 0, "fields": ["title"]],
    ["windowID": NSNull(), "fields": ["title"]],
    ["windowID": 1, "fields": NSNull()],
    ["windowID": 1, "fields": "title"],
    ["windowID": 1, "fields": [1]],
    ["windowID": 1, "fields": [] as [String]],
    ["windowID": 1, "fields": ["title", "title"]],
    ["windowID": 1, "fields": ["title", "Title"]],
    ["windowID": 1, "fields": ["title"], "spaceID": 2],
    ["windowID": 1, "fields": ["title"], "workflowID": NSNull()],
    ["windowID": 1, "fields": ["title"], "unexpected": true],
  ] {
    #expect(try selectorWireReply("window.details", version: version, fields: fields, at: endpoint)
      .error == .invalidRequest)
  }
  let valid: [String: Any] = ["windowID": 1, "fields": ["title"]]
  #expect(try selectorWireReply("window.details", version: version + 1, fields: valid, at: endpoint)
    .error == .protocolMismatch)
  #expect(try selectorWireReply("window.get", version: version, fields: valid, at: endpoint).error == .invalidRequest)
}

@Test @MainActor func `older service rejects projection as A distinct method`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    if request.method == "window.get" {
      return .init(requestID: request.requestID, windowList: .init(windows: [], focusedWindowID: nil))
    }
    #expect(request.method == "window.details")
    return .failed(.unsupportedMethod, requestID: request.requestID)
  }
  defer { peer.cancel() }

  #expect(try ServiceIPC.windowGet(1, at: endpoint).windowList != nil)
  #expect(try ServiceIPC.windowDetails(1, fields: [.title], at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `window details requires an explicit host callback`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, queryWindows: { _ in
    Issue.record("Projection fell back to the legacy query")
    return .init(windows: [], focusedWindowID: nil)
  }, status: { status })
  defer { server.stop() }

  #expect(try ServiceIPC.windowDetails(1, fields: [.title], at: endpoint).error == .unsupportedMethod)
}

@Test @MainActor func `window details rejects invalid host results and bounds the response`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let server = try ServiceIPC.Server(at: endpoint, queryWindowDetails: { id, _ in
    switch id {
    case 1: .init(id: 2, fields: ["title": .string("Wrong window")])
    case 2: .init(id: id, fields: ["title": .bool(true)])
    case 3: .init(id: id, fields: ["title": .null, "pid": .integer(42)])
    case 4: .init(id: id, fields: [:])
    default:
      .init(
        id: id,
        fields: ["title": .string(String(repeating: "a", count: ServiceIPC.Method.windowDetails.responseLimit))],
      )
    }
  }, status: { status })
  defer { server.stop() }

  for id: UInt32 in [1, 2, 3, 4] {
    #expect(try ServiceIPC.windowDetails(id, fields: [.title], at: endpoint).error == .invalidResponse)
  }
  #expect(try ServiceIPC.windowDetails(5, fields: [.title], at: endpoint).error == .responseTooLarge)
}

@Test @MainActor func `window details client rejects mismatched results from peers`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let peer = try testPeer(at: endpoint) { request in
    switch request.windowID {
    case 1: .init(requestID: request.requestID, windowDetails: .init(id: 2, fields: ["id": .integer(1)]))
    case 2: .init(requestID: request.requestID, windowDetails: .init(id: 2, fields: ["id": .integer(1)]))
    case 3: .init(requestID: request.requestID, windowDetails: .init(id: 3, fields: ["id": .null]))
    case 4: .init(requestID: request.requestID, windowDetails: .init(id: 4, fields: ["pid": .integer(4)]))
    case 5: .init(
        requestID: request.requestID,
        windowDetails: .init(id: 5, fields: ["id": .integer(5), "title": .null]),
      )
    case 6:
      .init(
        requestID: request.requestID, windowList: .init(windows: [], focusedWindowID: nil),
        windowDetails: .init(id: 6, fields: ["id": .integer(6)]),
      )
    default: .init(requestID: request.requestID, windowList: .init(windows: [], focusedWindowID: nil))
    }
  }
  defer { peer.cancel() }

  for id: UInt32 in [1, 2, 3, 4, 5, 6, 7] {
    #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.windowDetails(id, fields: [.id], at: endpoint)
    }
  }
}

private let invalidWindowValues: [(ServiceIPC.WindowField, ServiceIPC.WindowDetails.Value)] = [
  (.pid, .integer(0)),
  (.pid, .integer(-1)),
  (.pid, .integer(Int64(Int32.max) + 1)),
  (.frame, .frame(.init(x: -2, y: -3, width: -1, height: 0))),
  (.frame, .frame(.init(x: -2, y: -3, width: 0, height: -1))),
  (.alpha, .number(-0.25)),
  (.alpha, .number(1.25)),
  (.alpha, .integer(-1)),
  (.alpha, .integer(2)),
  (.displayID, .integer(-1)),
  (.displayID, .integer(Int64(UInt32.max) + 1)),
  (.displayID, .unsigned(.max)),
  (.displayID, .number(1.5)),
  (.displayID, .string("42")),
  (.displayID, .bool(true)),
  (.canMove, .integer(0)),
  (.canResize, .string("false")),
]

@Test @MainActor func `window details rejects out of range host and peer values`() throws {
  let endpoint = temporaryEndpoint()
  let peerEndpoint = temporaryEndpoint()
  defer {
    try? FileManager.default.removeItem(at: endpoint.directory)
    try? FileManager.default.removeItem(at: peerEndpoint.directory)
  }
  let values = invalidWindowValues
  let hostOnlyValues: [(ServiceIPC.WindowField, ServiceIPC.WindowDetails.Value)] = [
    (.frame, .frame(.init(x: 0, y: 0, width: .infinity, height: 1))),
    (.frame, .frame(.init(x: 0, y: 0, width: 1, height: .nan))),
    (.alpha, .number(.infinity)),
    (.alpha, .number(.nan)),
  ]
  let results = (values + hostOnlyValues).enumerated().map { index, entry in
    ServiceIPC.WindowDetails(id: UInt32(index + 1), fields: [entry.0.rawValue: entry.1])
  }
  let server = try ServiceIPC.Server(
    at: endpoint,
    queryWindowDetails: { id, _ in results[Int(id) - 1] },
    status: { status },
  )
  defer { server.stop() }
  let peer = try testPeer(at: peerEndpoint) { request in
    guard let id = request.windowID else { return nil }

    return .init(requestID: request.requestID, windowDetails: results[Int(id) - 1])
  }
  defer { peer.cancel() }

  for (index, entry) in (values + hostOnlyValues).enumerated() {
    let id = UInt32(index + 1)
    #expect(try ServiceIPC.windowDetails(id, fields: [entry.0], at: endpoint).error == .invalidResponse)
    if index < values.count {
      #expect(throws: ServiceIPC.Failure.invalidResponse) {
        try ServiceIPC.windowDetails(id, fields: [entry.0], at: peerEndpoint)
      }
    }
  }
}

@Test @MainActor func `window details accepts numeric boundaries and negative frame origins`() throws {
  let endpoint = temporaryEndpoint()
  defer { try? FileManager.default.removeItem(at: endpoint.directory) }
  let frame = ServiceIPC.WindowList.Row.Frame(x: -2, y: -3, width: 0, height: 0)
  let server = try ServiceIPC.Server(at: endpoint, queryWindowDetails: { id, _ in
    .init(id: id, fields: [
      "pid": .integer(Int64(Int32.max)), "frame": .frame(frame), "alpha": .integer(Int64(id) - 1),
      "displayID": id == 1 ? .integer(Int64(UInt32.max)) : .null,
    ])
  }, status: { status })
  defer { server.stop() }

  for id: UInt32 in [1, 2] {
    let response = try ServiceIPC.windowDetails(id, fields: [.pid, .frame, .alpha, .displayID], at: endpoint)
    #expect(response.windowDetails?.fields == [
      "pid": .integer(Int64(Int32.max)), "frame": .frame(frame), "alpha": .number(Double(id) - 1),
      "displayID": id == 1 ? .integer(Int64(UInt32.max)) : .null,
    ])
  }
}

@Test func `window details values use bare JSON`() throws {
  let json = """
  {"id":42,"fields":{"id":42,"isOnScreen":true,"alpha":1.0,"spaceIDs":[18446744073709551615],
    "bundleID":null,"title":"Fixture","layer":-1,"frame":{"x":0,"y":1.5,"width":640,"height":480}}}
  """
  let details = try JSONDecoder().decode(ServiceIPC.WindowDetails.self, from: Data(json.utf8))
  #expect(details.fields == [
    "id": .integer(42), "isOnScreen": .bool(true), "alpha": .number(1), "spaceIDs": .spaceIDs([.max]),
    "bundleID": .null, "title": .string("Fixture"), "layer": .integer(-1),
    "frame": .frame(.init(x: 0, y: 1.5, width: 640, height: 480)),
  ])
  let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(details)) as? [String: Any])
  let fields = try #require(object["fields"] as? [String: Any])
  #expect(fields["bundleID"] is NSNull)
  #expect(fields["id"] as? Int == 42)
  #expect(fields["layer"] as? Int == -1)
  #expect(fields["isOnScreen"] as? Bool == true)
  #expect(fields["alpha"] as? Double == 1)
  #expect(fields["title"] as? String == "Fixture")
  #expect((fields["spaceIDs"] as? [NSNumber])?.map(\.uint64Value) == [.max])
  #expect(fields["frame"] as? [String: Double] == ["x": 0, "y": 1.5, "width": 640, "height": 480])

  let malformedFrame = Data(#"{"x":0,"y":1,"width":640,"height":480,"title":"Unexpected"}"#.utf8)
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode(ServiceIPC.WindowDetails.Value.self, from: malformedFrame)
  }
}
