import Foundation
@testable import ServiceIPC
import Testing

private let status = ServiceIPC.Status(serviceVersion: "4.0.0", configuration: .loaded, hasSnapshot: true)

@Suite(.serialized)
@MainActor
struct InventoryProjectionTests {
  @Test(arguments: [
    (ServiceIPC.InventoryListQuery.displays, ["id", "uuid", "frame", "index", "hasFocus", "spaceIDs"], "displayID"),
    (.displaysOnSpace(.max), ["id", "uuid", "frame", "index", "hasFocus", "spaceIDs"], "app"),
    (.displaysOnWindow(.max), ["id", "uuid", "frame", "index", "hasFocus", "spaceIDs"], "displayUUID"),
    (.spaces, [
      "id",
      "uuid",
      "type",
      "desktopNumber",
      "isFullscreen",
      "isVisible",
      "displayIdentifier",
      "displayID",
      "displayUUID",
      "currentSpaceID",
      "index",
      "hasFocus",
    ], "pid"),
    (.spacesOnDisplay(.max), ["uuid", "displayUUID", "index", "hasFocus"], "spaceIDs"),
    (.spacesForWindow(.max), ["currentSpaceID", "index", "hasFocus"], "displayId"),
    (.windows(all: false), ["id", "pid", "app", "bundleID", "frame", "layer", "isOnScreen", "spaceIDs"], "hasFocus"),
    (.windows(all: true), ["id"], "index"),
    (.windowsOnDisplay(.max), ["spaceIDs"], "spaceIds"),
    (.windowsOnSpace(.max), ["bundleID"], "bundleId"),
  ])
  func `routes queries and validates column names`(
    query: ServiceIPC.InventoryListQuery, fields: [String], invalidField: String,
  ) throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let server = try ServiceIPC.Server(at: endpoint, projectInventory: { receivedQuery, receivedFields in
      #expect(receivedQuery == query)
      #expect(receivedFields == fields)
      return .init(rows: [])
    }, status: { status })
    defer { server.stop() }

    #expect(query.isValid(fields: fields))
    #expect(!query.isValid(fields: []))
    #expect(!query.isValid(fields: fields + fields))
    #expect(!query.isValid(fields: fields + [invalidField]))
    let reply = try ServiceIPC.projectInventory(query, fields: fields, at: endpoint)
    #expect(reply.inventoryProjection?.rows == [])
    #expect(reply.run == nil)
    #expect(try ServiceIPC.runStatus(#require(reply.requestID), at: endpoint).error == .runNotFound)
  }

  @Test func `uses bare unsigned integers and explicit null`() throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let firstUnsigned = UInt64(Int64.max) + 1
    let server = try ServiceIPC.Server(at: endpoint, projectInventory: { _, _ in
      .init(rows: [
        [
          "id": .unsigned(.max),
          "type": .unsigned(0),
          "currentSpaceID": .unsigned(firstUnsigned),
          "uuid": .null,
          "index": .integer(3),
        ],
        ["id": .integer(1), "type": .null, "currentSpaceID": .null, "uuid": .null, "index": .null],
      ])
    }, status: { status })
    defer { server.stop() }

    let fields = ["id", "type", "currentSpaceID", "uuid", "index"]
    let reply = try ServiceIPC.projectInventory(.spaces, fields: fields, at: endpoint)
    #expect(reply.inventoryProjection?.rows == [
      [
        "id": .unsigned(.max),
        "type": .integer(0),
        "currentSpaceID": .unsigned(firstUnsigned),
        "uuid": .null,
        "index": .integer(3),
      ],
      ["id": .integer(1), "type": .null, "currentSpaceID": .null, "uuid": .null, "index": .null],
    ])
    let jsonData = try JSONEncoder().encode(reply)
    let json = try #require(String(data: jsonData, encoding: .utf8))
    #expect(json.contains(#""id":18446744073709551615"#))
    #expect(json.contains(#""uuid":null"#))
  }

  @Test(arguments: [
    ServiceIPC.WindowDetails.Value.integer(0), .integer(-1), .integer(Int64(UInt32.max) + 1), .number(1.25),
    .string("2"),
  ])
  func `rejects invalid indexes`(index: ServiceIPC.WindowDetails.Value) {
    let projection = ServiceIPC.InventoryProjection(rows: [["index": index]])
    #expect(!projection.matches(.displaysOnWindow(42), fields: ["index"]))
    #expect(!projection.matches(.spacesOnDisplay(1), fields: ["index"]))
  }

  @Test(arguments: [
    (ServiceIPC.WindowDetails.Value.bool(true), true), (.bool(false), true), (.null, true), (.integer(1), false),
  ])
  func `requires nullable boolean for focus`(value: ServiceIPC.WindowDetails.Value, valid: Bool) {
    let projection = ServiceIPC.InventoryProjection(rows: [["hasFocus": value]])
    #expect(projection.matches(.displaysOnSpace(42), fields: ["hasFocus"]) == valid)
    #expect(projection.matches(.spacesForWindow(42), fields: ["hasFocus"]) == valid)
  }

  @Test(arguments: [
    (ServiceIPC.WindowDetails.Value.spaceIDs([.max, 9]), true), (.spaceIDs([]), true), (.null, true), (
      .integer(9),
      false,
    ),
  ])
  func `requires nullable array for display space IDs`(value: ServiceIPC.WindowDetails.Value, valid: Bool) {
    let projection = ServiceIPC.InventoryProjection(rows: [["spaceIDs": value]])
    #expect(projection.matches(.displaysOnWindow(42), fields: ["spaceIDs"]) == valid)
  }

  @Test func `rejects malformed requests`() throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let server = try ServiceIPC.Server(at: endpoint, projectInventory: { _, _ in
      Issue.record("Invalid projection invoked the host")
      return .init(rows: [])
    }, status: { status })
    defer { server.stop() }

    let zeroSelectors: [ServiceIPC.InventoryListQuery] = [
      .displaysOnSpace(0), .displaysOnWindow(0), .spacesOnDisplay(0), .spacesForWindow(0),
      .windowsOnDisplay(0), .windowsOnSpace(0),
    ]
    for query in zeroSelectors {
      #expect(throws: ServiceIPC.Failure.invalidRequest) {
        try ServiceIPC.projectInventory(query, fields: ["id"], at: endpoint)
      }
    }
    for fields: [String: Any] in [
      ["fields": ["id"]],
      ["query": ["displays": [:]]],
      ["query": ["displays": [:]], "fields": ["id"], "runID": NSNull()],
      ["query": ["displays": [:]], "fields": ["id"], "runID": 1],
      ["query": ["displays": ["windowID": 1]], "fields": ["id"]],
      ["query": ["displays": [:], "unexpected": [:]], "fields": ["id"]],
      ["query": ["windows": ["all": 1]], "fields": ["id"]],
      ["query": ["displaysOnSpace": ["_0": 0]], "fields": ["id"]],
      ["query": ["displaysOnWindow": ["_0": UInt64(UInt32.max) + 1]], "fields": ["id"]],
      ["query": ["displays": [:]], "fields": ["ID"]],
      ["query": ["displays": [:]], "fields": ["id", "id"]],
      ["query": ["windows": ["all": false]], "fields": ["index"]],
    ] {
      let reply = try selectorWireReply(
        "inventory.project",
        version: ServiceIPC.protocolVersion,
        fields: fields,
        at: endpoint,
      )
      #expect(reply.error == .invalidRequest)
    }
  }

  @Test func `older peers refuse the distinct method`() throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let peer = try testPeer(at: endpoint) { request in
      if request.method == "display.list" {
        return .init(requestID: request.requestID, displayList: .init(displays: []))
      }
      #expect(request.method == "inventory.project")
      return .failed(.unsupportedMethod, requestID: request.requestID)
    }
    defer { peer.cancel() }

    #expect(try ServiceIPC.displayList(at: endpoint).displayList != nil)
    #expect(try ServiceIPC.projectInventory(.displays, fields: ["uuid"], at: endpoint).error == .unsupportedMethod)
  }

  @Test func `requires an explicit host callback`() throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let server = try ServiceIPC.Server(at: endpoint, listDisplays: {
      Issue.record("Projection invoked the legacy list")
      return .init(displays: [])
    }, status: { status })
    defer { server.stop() }

    #expect(try ServiceIPC.projectInventory(.displays, fields: ["uuid"], at: endpoint).error == .unsupportedMethod)
  }

  @Test(arguments: [
    ["id": ServiceIPC.WindowDetails.Value.integer(1)],
    ["uuid": .null, "id": .integer(1), "spaceIDs": .spaceIDs([])],
    ["uuid": .null, "id": .null],
    ["uuid": .integer(1), "id": .integer(1)],
    ["uuid": .null, "id": .number(1.25)],
    ["uuid": .null, "id": .integer(-1)],
    ["uuid": .null, "id": .unsigned(UInt64(UInt32.max) + 1)],
  ])
  func `rejects invalid host and peer rows`(row: [String: ServiceIPC.WindowDetails.Value]) throws {
    let endpoint = temporaryEndpoint()
    let peerEndpoint = temporaryEndpoint()
    defer {
      try? FileManager.default.removeItem(at: endpoint.directory)
      try? FileManager.default.removeItem(at: peerEndpoint.directory)
    }
    let projection = ServiceIPC.InventoryProjection(rows: [row])
    let server = try ServiceIPC.Server(at: endpoint, projectInventory: { _, _ in projection }, status: { status })
    defer { server.stop() }
    let peer = try testPeer(at: peerEndpoint) { request in
      .init(requestID: request.requestID, inventoryProjection: projection)
    }
    defer { peer.cancel() }

    #expect(try ServiceIPC.projectInventory(.displays, fields: ["id", "uuid"], at: endpoint).error == .invalidResponse)
    #expect(throws: ServiceIPC.Failure.invalidResponse) {
      try ServiceIPC.projectInventory(.displays, fields: ["id", "uuid"], at: peerEndpoint)
    }
  }

  @Test(arguments: [false, true])
  func `rejects mixed and legacy payloads`(includeProjection: Bool) throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let peer = try testPeer(at: endpoint) { request in
      .init(
        requestID: request.requestID, displayList: .init(displays: []),
        inventoryProjection: includeProjection ? .init(rows: []) : nil,
      )
    }
    defer { peer.cancel() }

    #expect(throws: ServiceIPC.Failure.invalidResponse) {
      try ServiceIPC.projectInventory(.displays, fields: ["id"], at: endpoint)
    }
    if includeProjection {
      #expect(throws: ServiceIPC.Failure.invalidResponse) { try ServiceIPC.displayList(at: endpoint) }
    }
  }

  @Test func `responses use the inventory frame limit`() throws {
    let endpoint = temporaryEndpoint()
    defer { try? FileManager.default.removeItem(at: endpoint.directory) }
    let app = String(repeating: "a", count: ServiceIPC.Socket.defaultFrameLimit)
    let oversized = String(repeating: "a", count: 1_048_576)
    let server = try ServiceIPC.Server(at: endpoint, projectInventory: { query, _ in
      .init(rows: [["app": .string(query == .windows(all: true) ? oversized : app)]])
    }, status: { status })
    defer { server.stop() }

    let fields = ["app"]
    let reply = try ServiceIPC.projectInventory(.windows(all: false), fields: fields, at: endpoint)
    #expect(reply.inventoryProjection?.rows == [["app": .string(app)]])
    #expect(try ServiceIPC.projectInventory(.windows(all: true), fields: fields, at: endpoint)
      .error == .responseTooLarge)
  }
}
