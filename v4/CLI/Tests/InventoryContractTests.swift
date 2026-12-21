import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test func `display list prints service rows and preserves JSON envelope`() throws {
  let fixture = try EndpointFixture()
  let uuid = try #require(UUID(uuidString: "71A09DDE-36B0-4442-B159-813680B5CDE3"))
  let list = ServiceIPC.DisplayList(displays: [
    .init(id: 8, uuid: uuid, frame: .init(x: -1280.5, y: 20, width: 1280, height: 720)),
    .init(id: 2, uuid: nil, frame: .init(x: 0, y: 0, width: 1920, height: 1080)),
  ])
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == "display.list")
    return .init(requestID: request.requestID, displayList: list)
  }

  let json = try fixture.runWithReply(["display", "list", "--json"], reply: reply)
  #expect(json.code == 0)
  let response = try json.decode()
  #expect(response.requestID != nil)
  #expect(response.displayList == list)
  #expect(response.error == nil)

  let plain = try fixture.runWithReply(["display", "list"], reply: reply)
  #expect(plain.code == 0)
  #expect(plain.stdout == "8\t\(uuid.uuidString)\t-1280.5\t20.0\t1280.0\t720.0\n2\t\t0.0\t0.0\t1920.0\t1080.0\n")
  #expect(plain.stderr.isEmpty)
}

@Test func `space list prints grouped rows with unknown fields blank and preserves JSON envelope`() throws {
  let fixture = try EndpointFixture()
  let displayUUID = try #require(UUID(uuidString: "71A09DDE-36B0-4442-B159-813680B5CDE3"))
  let spaceUUID = try #require(UUID(uuidString: "53CC565B-6BA1-46DC-B7BC-5071CF247A5A"))
  let currentSpaceID: UInt64 = 9_007_199_254_740_993
  let list = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: "Main", displayID: 8, displayUUID: displayUUID, currentSpaceID: currentSpaceID, spaces: [
      .init(id: currentSpaceID, uuid: spaceUUID, type: 0, desktopNumber: 1, isFullscreen: false, isVisible: true),
      .init(id: 41, uuid: nil, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: false),
    ]),
    .init(displayIdentifier: "Unmatched", displayID: nil, displayUUID: nil, currentSpaceID: nil, spaces: [
      .init(id: 193, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil),
    ]),
  ])
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == "space.list")
    return .init(requestID: request.requestID, spaceList: list)
  }

  let json = try fixture.runWithReply(["space", "list", "--json"], reply: reply)
  #expect(json.code == 0)
  let response = try json.decode()
  #expect(response.requestID != nil)
  #expect(response.spaceList == list)
  #expect(response.error == nil)

  let plain = try fixture.runWithReply(["space", "list"], reply: reply)
  let prefix = "Main\t8\t\(displayUUID.uuidString)\t\(currentSpaceID)\t"
  #expect(plain.code == 0)
  #expect(plain.stdout == prefix + "\(currentSpaceID)\t\(spaceUUID.uuidString)\t0\t1\tfalse\ttrue\n"
    + prefix + "41\t\t4\t\ttrue\tfalse\n"
    + "Unmatched\t\t\t\t193\t\t\t\t\t\n")
  #expect(plain.stderr.isEmpty)
}

@Test(arguments: [
  ("display", ServiceIPC.Failure.displayQueryFailed),
  ("space", ServiceIPC.Failure.spaceQueryUnavailable),
])
func `inventory errors preserve service failure without retrying`(
  command: String,
  queryFailure: ServiceIPC.Failure,
) throws {
  let fixture = try EndpointFixture()
  for failure in [ServiceIPC.Failure.unsupportedMethod, queryFailure] {
    let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
      #expect(request.method == "\(command).list")
      return .failed(failure, requestID: request.requestID)
    }

    let json = try fixture.runWithReply([command, "list", "--json"], reply: reply)
    #expect(json.code == 4)
    let response = try json.decode()
    #expect(response.error == failure)
    #expect(response.requestID != nil)

    let plain = try fixture.runWithReply([command, "list"], reply: reply)
    #expect(plain.code == 4)
    #expect(plain.stdout.isEmpty)
    #expect(plain.stderr == failure.localizedDescription + "\n")
  }
}

@Test(arguments: nativeSelectors + currentQueries + indexQueries + orderedQueries + positionQueries)
func `inventory selectors send exact requests and reuse inventory output`(arguments: [String], method: String) throws {
  let fixture = try EndpointFixture()
  let expectedIndex = inventoryIndex(method)
  let expectedSelector = method.hasSuffix(".ordered") || method == "display.position" ? arguments[2] : nil
  let currentSpaceID: UInt64 = method == "space.current" ? .max : 1
  let display = ServiceIPC.DisplayList(displays: [
    .init(id: .max, uuid: nil, frame: .init(x: 0, y: 0, width: 1920, height: 1080)),
  ])
  let space = ServiceIPC.SpaceList(groups: [
    .init(displayIdentifier: "Main", displayID: .max, displayUUID: nil, currentSpaceID: currentSpaceID, spaces: [
      .init(id: .max, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: false),
    ]),
  ])
  let window = ServiceIPC.WindowList(windows: [
    .init(
      id: .max, pid: 42, app: "Fixture", bundleID: nil, layer: 0, isOnScreen: method == "window.mouse",
      frame: .init(x: 0, y: 0, width: 400, height: 300), spaceIDs: [.max],
    ),
  ], focusedWindowID: method == "window.current" ? .max : nil)
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == method)
    #expect(request.windowScope == nil)
    #expect(request.displayID == (method == "display.get" || method.hasSuffix("-on-display") ? .max : nil))
    #expect(request.spaceID == (method == "space.get" || method.hasSuffix("-on-space") ? .max : nil))
    let selectsWindow = ["window.get", "display.list-on-window", "space.list-for-window"].contains(method)
    #expect(request.windowID == (selectsWindow ? .max : nil))

    switch arguments[0] {
    case "display": return .init(requestID: request.requestID, displayList: display)
    case "space": return .init(requestID: request.requestID, spaceList: space)
    default: return .init(requestID: request.requestID, windowList: window)
    }
  }

  let json = try fixture.runWithReply(
    arguments + ["--json"], expectedIndex: expectedIndex, expectedSelector: expectedSelector, reply: reply,
  )
  #expect(json.code == 0)
  let response = try json.decode()
  #expect(response.requestID != nil)
  #expect(response.error == nil)
  #expect(response.displayList == (arguments[0] == "display" ? display : nil))
  #expect(response.spaceList == (arguments[0] == "space" ? space : nil))
  #expect(response.windowList == (arguments[0] == "window" ? window : nil))

  let plain = try fixture.runWithReply(
    arguments, expectedIndex: expectedIndex, expectedSelector: expectedSelector, reply: reply,
  )
  #expect(plain.code == 0)
  #expect(plain.stderr.isEmpty)
  let expected = inventoryText(arguments[0], currentSpaceID: currentSpaceID)
  #expect(plain.stdout == expected)
}

@Test(arguments: [
  (["display", "list"], ServiceIPC.InventoryListQuery.displays),
  (["display", "list", "--space", "\(UInt64.max)"], .displaysOnSpace(.max)),
  (["display", "list", "--window", "\(UInt32.max)"], .displaysOnWindow(.max)),
  (["space", "list"], .spaces),
  (["space", "list", "--display", "\(UInt32.max)"], .spacesOnDisplay(.max)),
  (["space", "list", "--window", "\(UInt32.max)"], .spacesForWindow(.max)),
  (["window", "list"], .windows(all: false)),
  (["window", "list", "--all"], .windows(all: true)),
  (["window", "list", "--display", "\(UInt32.max)"], .windowsOnDisplay(.max)),
  (["window", "list", "--space", "\(UInt64.max)"], .windowsOnSpace(.max)),
])
func `inventory projections send exact selectors and print no rows for empty lists`(
  arguments: [String], query: ServiceIPC.InventoryListQuery,
) throws {
  let fixture = try EndpointFixture()
  let fields = switch arguments[0] {
  case "display": ["id", "index", "hasFocus", "spaceIDs"]
  case "space": ["id", "index", "hasFocus"]
  default: ["id"]
  }
  let result = try fixture.runWithInventoryReply(arguments + ["--fields", fields.joined(separator: ",")]) { request in
    #expect(request.query == query)
    #expect(request.fields == fields)
    return .init(requestID: request.requestID, inventoryProjection: .init(rows: []))
  }
  #expect(result.code == 0)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.isEmpty)
}

@Test func `inventory projections preserve display space ID order and empty groups`() throws {
  let fixture = try EndpointFixture()
  let result = try fixture.runWithInventoryReply(["display", "list", "--fields", "spaceIDs"]) {
    #expect($0.query == .displays)
    #expect($0.fields == ["spaceIDs"])
    return .init(requestID: $0.requestID, inventoryProjection: .init(rows: [
      ["spaceIDs": .spaceIDs([.max, 9])],
      ["spaceIDs": .spaceIDs([])],
      ["spaceIDs": .null],
    ]))
  }
  #expect(result.code == 0)
  #expect(result.stdout == "[\(UInt64.max),9]\n[]\nnull\n")
}

@Test(arguments: [false, true])
func `inventory projections print focus in requested column order`(focusAvailable: Bool) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.runWithInventoryReply(["space", "list", "--display", "42", "--fields", "hasFocus,index"]) {
    #expect($0.query == .spacesOnDisplay(42))
    #expect($0.fields == ["hasFocus", "index"])
    return .init(requestID: $0.requestID, inventoryProjection: .init(rows: [
      ["hasFocus": focusAvailable ? .bool(false) : .null, "index": .integer(2)],
      ["hasFocus": focusAvailable ? .bool(true) : .null, "index": .integer(3)],
    ]))
  }
  #expect(result.code == 0)
  #expect(result.stdout == (focusAvailable ? "false\t2\ntrue\t3\n" : "null\t2\nnull\t3\n"))
}

@Test func `inventory projections print ordered JSON values and preserve the envelope`() throws {
  let fixture = try EndpointFixture()
  let fields = ["app", "spaceIDs", "bundleID", "frame", "isOnScreen", "id"]
  let arguments = ["window", "list", "--all", "--fields", fields.joined(separator: ",")]
  let app = "Café 🧪\t\"quoted\"\nsecond line"
  let frame = ServiceIPC.WindowList.Row.Frame(x: -20.5, y: 2, width: 400, height: 300)
  let projection = ServiceIPC.InventoryProjection(rows: [
    [
      "app": .string(app), "spaceIDs": .spaceIDs([UInt64.max]), "bundleID": .null,
      "frame": .frame(frame), "isOnScreen": .bool(false), "id": .integer(Int64(UInt32.max)),
    ],
    [
      "app": .string("Other"), "spaceIDs": .null, "bundleID": .string("com.example.fixture"),
      "frame": .frame(frame), "isOnScreen": .bool(true), "id": .integer(1),
    ],
  ])
  let reply: (ServiceIPC.InventoryProjectionRequest) -> ServiceIPC.Response = { request in
    #expect(request.query == .windows(all: true))
    #expect(request.fields == fields)
    return .init(requestID: request.requestID, inventoryProjection: projection)
  }

  let plain = try fixture.runWithInventoryReply(arguments, reply: reply)
  #expect(plain.code == 0)
  #expect(plain.stderr.isEmpty)
  #expect(plain.stdout == """
  "Café 🧪\\t\\"quoted\\"\\nsecond line"\t[\(UInt64.max)]\tnull\t{"height":300,"width":400,"x":-20.5,\
  "y":2}\tfalse\t\(UInt32.max)
  "Other"\tnull\t"com.example.fixture"\t{"height":300,"width":400,"x":-20.5,"y":2}\ttrue\t1

  """)

  let json = try fixture.runWithInventoryReply(arguments + ["--json"], reply: reply)
  #expect(json.code == 0)
  let response = try json.decode()
  #expect(response.requestID != nil)
  #expect(response.error == nil)
  #expect(response.inventoryProjection == projection)
  #expect(response.windowList == nil)
}

@Test(arguments: [ServiceIPC.Failure.unsupportedMethod, .invalidRequest])
func `older service rejects index projections without fallback`(failure: ServiceIPC.Failure) throws {
  let fixture = try EndpointFixture()
  let arguments = ["space", "list", "--window", "42", "--fields", "index"]
  let reply: (ServiceIPC.InventoryProjectionRequest) -> ServiceIPC.Response = { request in
    #expect(request.query == .spacesForWindow(42))
    #expect(request.fields == ["index"])
    return .failed(failure, requestID: request.requestID)
  }

  let plain = try fixture.runWithInventoryReply(arguments, reply: reply)
  #expect(plain.code == 4)
  #expect(plain.stdout.isEmpty)
  #expect(plain.stderr == failure.localizedDescription + "\n")

  let json = try fixture.runWithInventoryReply(arguments + ["--json"], reply: reply)
  #expect(json.code == 4)
  let response = try json.decode()
  #expect(response.error == failure)
  #expect(response.requestID != nil)
  #expect(response.inventoryProjection == nil)
}

@Test(arguments: nativeSelectors + currentQueries + indexQueries + orderedQueries + positionQueries)
func `inventory selectors preserve failures without falling back`(arguments: [String], method: String) throws {
  let fixture = try EndpointFixture()
  let expectedSelector = method.hasSuffix(".ordered") || method == "display.position" ? arguments[2] : nil
  let failures: [ServiceIPC.Failure] = switch method {
  case "display.ordered", "space.ordered":
    [.unsupportedMethod, .queryTargetNotFound, .queryOrderUnavailable]
      + (expectedSelector == "prev" || expectedSelector == "next" ? [.queryCurrentUnavailable] : [])
  case "display.at-index", "space.at-index": [.unsupportedMethod, .queryTargetNotFound, .queryOrderUnavailable]
  case "display.current", "space.current", "window.current": [.unsupportedMethod, .queryCurrentUnavailable]
  case "display.position" where expectedSelector != "mouse":
    [.unsupportedMethod, .queryTargetNotFound, .queryCurrentUnavailable, .displayQueryFailed]
  case "display.position", "space.mouse": [.unsupportedMethod, .queryTargetNotFound, .queryPointerUnavailable]
  case "window.mouse": [.unsupportedMethod, .queryTargetNotFound, .queryPointerUnavailable, .accessibilityRequired]
  default: [.unsupportedMethod, .queryTargetNotFound, .queryMembershipUnavailable]
  }
  for failure in failures {
    let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
      #expect(request.method == method)
      return .failed(failure, requestID: request.requestID)
    }

    let json = try fixture.runWithReply(arguments + ["--json"], expectedSelector: expectedSelector, reply: reply)
    #expect(json.code == 4)
    let response = try json.decode()
    #expect(response.requestID != nil)
    #expect(response.error == failure)
    #expect(response.displayList == nil && response.spaceList == nil && response.windowList == nil)

    let plain = try fixture.runWithReply(arguments, expectedSelector: expectedSelector, reply: reply)
    #expect(plain.code == 4)
    #expect(plain.stdout.isEmpty)
    #expect(plain.stderr == failure.localizedDescription + "\n")
  }
}

@Test func `window focused still uses the legacy window list`() throws {
  let fixture = try EndpointFixture()
  let list = ServiceIPC.WindowList(windows: [], focusedWindowID: nil)
  let result = try fixture.runWithReply(["window", "focused", "--json"]) { request in
    #expect(request.method == "window.list")
    #expect(request.windowScope == .focused)
    return .init(requestID: request.requestID, windowList: list)
  }
  #expect(result.code == 0)
  #expect(try result.decode().windowList == list)
}

@Test func `older service still accepts unfiltered window list all`() throws {
  let fixture = try EndpointFixture()
  for flags in [["--all", "--json"], ["--json", "--all"]] {
    let json = try fixture.runWithReply(["window", "list"] + flags) { request in
      #expect(request.method == "window.list")
      #expect(request.windowScope == .all)
      #expect(request.windowID == nil && request.displayID == nil && request.spaceID == nil)
      return .init(requestID: request.requestID, windowList: .init(windows: [], focusedWindowID: nil))
    }
    #expect(json.code == 0)
    #expect(try json.decode().windowList == .init(windows: [], focusedWindowID: nil))
  }
}

private func inventoryIndex(_ method: String) -> UInt32? {
  switch method {
  case "display.at-index": 1
  case "space.at-index": .max
  default: nil
  }
}

private func inventoryText(_ command: String, currentSpaceID: UInt64) -> String {
  switch command {
  case "display": "\(UInt32.max)\t\t0.0\t0.0\t1920.0\t1080.0\n"
  case "space": "Main\t\(UInt32.max)\t\t\(currentSpaceID)\t\(UInt64.max)\t\t\t\t\tfalse\n"
  default: "\(UInt32.max)\t42\tFixture\n"
  }
}
