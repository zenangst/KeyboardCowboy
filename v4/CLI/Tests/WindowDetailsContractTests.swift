import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test func `window details preserve projection and plain field order`() throws {
  let fixture = try EndpointFixture()
  let title = "Café 🧪\t\"quoted\"\nsecond line"
  let fields: [ServiceIPC.WindowField] = [
    .title, .bundleID, .id, .pid, .app, .frame, .layer, .isOnScreen, .spaceIDs,
    .alpha, .isAppHidden, .isMinimized, .role, .subrole,
  ]
  let details = ServiceIPC.WindowDetails(id: .max, fields: [
    "title": .string(title), "bundleID": .null, "id": .integer(Int64(UInt32.max)),
    "pid": .integer(42), "app": .string("Fixture"),
    "frame": .frame(.init(x: -20.5, y: 2, width: 400, height: 300)),
    "layer": .integer(0), "isOnScreen": .bool(true), "spaceIDs": .spaceIDs([UInt64.max]),
    "alpha": .number(0.5), "isAppHidden": .bool(false), "isMinimized": .bool(true),
    "role": .string("AXWindow"), "subrole": .null,
  ])
  let arguments = ["window", "get", "\(UInt32.max)", "--fields", fields.map(\.rawValue).joined(separator: ",")]
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == "window.details")
    #expect(request.windowID == .max)
    return .init(requestID: request.requestID, windowDetails: details)
  }

  let plain = try fixture.runWithReply(arguments, expectedWindowFields: fields, reply: reply)
  #expect(plain.code == 0)
  #expect(plain.stderr.isEmpty)
  #expect(plain.stdout == """
  title\t"Café 🧪\\t\\"quoted\\"\\nsecond line"
  bundleID\tnull
  id\t\(UInt32.max)
  pid\t42
  app\t"Fixture"
  frame\t{"height":300,"width":400,"x":-20.5,"y":2}
  layer\t0
  isOnScreen\ttrue
  spaceIDs\t[\(UInt64.max)]
  alpha\t0.5
  isAppHidden\tfalse
  isMinimized\ttrue
  role\t"AXWindow"
  subrole\tnull

  """)

  let json = try fixture.runWithReply(arguments + ["--json"], expectedWindowFields: fields, reply: reply)
  #expect(json.code == 0)
  let response = try json.decode()
  #expect(response.requestID != nil)
  #expect(response.error == nil)
  #expect(response.windowDetails == details)
  #expect(response.windowList == nil)
}

@Test(arguments: [
  (ServiceIPC.WindowField.isMinimized, ServiceIPC.WindowDetails.Value.null, "null"),
  (.displayID, .null, "null"),
  (.displayID, .integer(Int64(UInt32.max)), String(UInt32.max)),
])
func `window details request only the named fields`(
  field: ServiceIPC.WindowField, value: ServiceIPC.WindowDetails.Value, rendered: String,
) throws {
  let fixture = try EndpointFixture()
  let details = ServiceIPC.WindowDetails(id: 42, fields: [field.rawValue: value])
  let arguments = ["window", "get", "42", "--fields", field.rawValue]
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == "window.details")
    #expect(request.windowID == 42)
    return .init(requestID: request.requestID, windowDetails: details)
  }

  let plain = try fixture.runWithReply(arguments, expectedWindowFields: [field], reply: reply)
  #expect(plain.code == 0)
  #expect(plain.stdout == "\(field.rawValue)\t\(rendered)\n")
  #expect(plain.stderr.isEmpty)

  let json = try fixture.runWithReply(arguments + ["--json"], expectedWindowFields: [field], reply: reply)
  #expect(json.code == 0)
  #expect(try json.decode().windowDetails == details)
}

@Test func `window details prints move and resize capabilities`() throws {
  let fixture = try EndpointFixture()
  let fields: [ServiceIPC.WindowField] = [.canMove, .canResize]
  let details = ServiceIPC.WindowDetails(id: 42, fields: ["canMove": .bool(false), "canResize": .null])
  let arguments = ["window", "get", "42", "--fields", "canMove,canResize"]
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == "window.details")
    #expect(request.windowID == 42)
    return .init(requestID: request.requestID, windowDetails: details)
  }

  let plain = try fixture.runWithReply(arguments, expectedWindowFields: fields, reply: reply)
  #expect(plain.code == 0)
  #expect(plain.stdout == "canMove\tfalse\ncanResize\tnull\n")

  let json = try fixture.runWithReply(arguments + ["--json"], expectedWindowFields: fields, reply: reply)
  #expect(json.code == 0)
  #expect(try json.decode().windowDetails == details)
}

@Test func `older service rejects window details without fallback`() throws {
  let fixture = try EndpointFixture()
  let arguments = ["window", "get", "42", "--fields", "title"]
  let reply: (ServiceIPC.Request) -> ServiceIPC.Response = { request in
    #expect(request.method == "window.details")
    #expect(request.windowID == 42)
    return .failed(.unsupportedMethod, requestID: request.requestID)
  }

  let plain = try fixture.runWithReply(arguments, expectedWindowFields: [.title], reply: reply)
  #expect(plain.code == 4)
  #expect(plain.stdout.isEmpty)
  #expect(plain.stderr == ServiceIPC.Failure.unsupportedMethod.localizedDescription + "\n")

  let json = try fixture.runWithReply(arguments + ["--json"], expectedWindowFields: [.title], reply: reply)
  #expect(json.code == 4)
  let response = try json.decode()
  #expect(response.error == .unsupportedMethod)
  #expect(response.requestID != nil)
  #expect(response.windowDetails == nil)
}
