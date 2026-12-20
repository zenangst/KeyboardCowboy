import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

private let loaded = ServiceIPC.Status(serviceVersion: "fixture", configuration: .loaded, hasSnapshot: true)

private let chosenRunID = UUID(uuidString: "158E8B41-20D4-4646-A543-ABBC10387C56")!

private let nativeSelectors = [
  (["display", "get", "\(UInt32.max)"], "display.get"),
  (["display", "list", "--space", "\(UInt64.max)"], "display.list-on-space"),
  (["display", "list", "--window", "\(UInt32.max)"], "display.list-on-window"),
  (["space", "get", "\(UInt64.max)"], "space.get"),
  (["space", "list", "--display", "\(UInt32.max)"], "space.list-on-display"),
  (["space", "list", "--window", "\(UInt32.max)"], "space.list-for-window"),
  (["window", "get", "\(UInt32.max)"], "window.get"),
  (["window", "list", "--display", "\(UInt32.max)"], "window.list-on-display"),
  (["window", "list", "--space", "\(UInt64.max)"], "window.list-on-space"),
]

private let currentQueries = [
  (["display", "get", "current"], "display.current"),
  (["space", "get", "current"], "space.current"),
  (["window", "get", "current"], "window.current"),
]

private let indexQueries = [
  (["display", "get", "index:0001"], "display.at-index"),
  (["space", "get", "index:\(UInt32.max)"], "space.at-index"),
]

private let orderedSelectors = ["first", "last", "prev", "next"]
private let orderedQueries = ["display", "space"].flatMap { command in
  orderedSelectors.map { ([command, "get", $0], "\(command).ordered") }
}

private let positionQueries = ["north", "east", "south", "west", "mouse"].map {
  (["display", "get", $0], "display.position")
} + [(["space", "get", "mouse"], "space.mouse"), (["window", "get", "mouse"], "window.mouse")]

@Test(arguments: [
  [], ["status"], ["window"], ["display"], ["space"], ["workflow"], ["command"], ["run"],
  ["window", "list"], ["display", "list"], ["space", "list"], ["workflow", "list"], ["command", "list"],
  ["window", "get"], ["display", "get"], ["space", "get"], ["window", "focused"],
  ["workflow", "run"], ["command", "run"], ["run", "status"], ["run", "cancel"],
] + currentQueries.map(\.0) + orderedQueries.map(\.0) + positionQueries.map(\.0), ["--help", "-h"])
func helpIsAvailableOffline(topic: [String], flag: String) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.withListener { _ in try fixture.run(topic + [flag]) }
  #expect(result.code == 0)
  #expect(result.stdout.hasPrefix("Usage: kc status"))
  #expect(result.stdout.contains("kc command run open.app.in-space <bundle-id> [--json]"))
  #expect(result.stdout.contains("kc run status <run-id> [--json]"))
  #expect(result.stdout.contains("kc run cancel <run-id> [--json]"))
  #expect(result.stdout.contains("space.next [--wrap]"))
  #expect(result.stdout.contains("space.previous [--wrap]"))
  #expect(result.stdout.contains("window.focus.last [--across-spaces]"))
  #expect(result.stdout.contains("system.notifications.open|system.notifications.openDetails"))
  #expect(result.stdout.contains("kc run status <run-id>"))
  #expect(result.stdout.contains("do not resubmit the effect"))
  #expect(result.stdout.contains("kc display list [--json]"))
  #expect(result.stdout.contains("kc display list --space <space-id> [--json]"))
  #expect(result.stdout.contains("kc display list --window <window-id> [--json]"))
  #expect(result.stdout.contains("kc space list [--json]"))
  #expect(result.stdout.contains("kc display get <display-id> [--json]"))
  #expect(result.stdout.contains("kc display get current [--json]"))
  #expect(result.stdout.contains("kc display get index:N [--json]"))
  #expect(result.stdout.contains("kc display get first|last|prev|next [--json]"))
  #expect(result.stdout.contains("kc display get north|east|south|west|mouse [--json]"))
  #expect(result.stdout.contains("kc space get <space-id> [--json]"))
  #expect(result.stdout.contains("kc space get current [--json]"))
  #expect(result.stdout.contains("kc space get index:N [--json]"))
  #expect(result.stdout.contains("kc space get first|last|prev|next [--json]"))
  #expect(result.stdout.contains("kc space get mouse [--json]"))
  #expect(result.stdout.contains("index:N selects a one-based position"))
  #expect(result.stdout.contains("Spaces use Mission Control order"))
  #expect(!result.stdout.contains("kc window get index:"))
  #expect(!result.stdout.contains("kc window get first|last|prev|next"))
  #expect(result.stdout.contains("kc space list --display <display-id> [--json]"))
  #expect(result.stdout.contains("kc space list --window <window-id> [--json]"))
  #expect(result.stdout.contains("kc window get <window-id> [--json]"))
  #expect(result.stdout.contains("kc window get current [--json]"))
  #expect(result.stdout.contains("kc window get mouse [--json]"))
  #expect(result.stdout.contains("kc window get <window-id> --fields <comma-separated-field-names> [--json]"))
  #expect(result.stdout.contains(ServiceIPC.WindowField.allCases.map(\.rawValue).joined(separator: ", ")))
  #expect(result.stdout.contains("displayID is the verified managed display"))
  #expect(result.stdout.contains("canMove and canResize report whether Accessibility can set position and size."))
  #expect(result.stdout.contains("kc window list --display <display-id> [--json]"))
  #expect(result.stdout.contains("kc window list --space <space-id> [--json]"))
  #expect(result.stdout.contains("Append --fields <comma-separated-field-names> [--json]"))
  #expect(result.stdout.contains("Display: id, uuid, frame"))
  #expect(result.stdout.contains("displayIdentifier, displayID, displayUUID, currentSpaceID"))
  #expect(result.stdout.contains("Window: id, pid, app, bundleID, frame, layer, isOnScreen, spaceIDs"))
  #expect(result.stdout.contains("--detach cannot be used with --output."))
  #expect(result.stderr.isEmpty)
}

@Test(arguments: [
  ["workflow", "run", "--json"], ["command", "run", "open.url", "https://example.com/", "--app", "--json"],
  ["command", "run", "text.insert"], ["command", "run", "text.insert", "--json"],
  ["status", "--unexpected", "--json"],
  ["display"], ["display", "list", "--all"], ["display", "list", "--json", "--json"],
  ["space"], ["space", "list", "extra"], ["space", "list", "--json", "--help"],
  ["display", "get"], ["display", "get", ""], ["display", "get", "0"], ["display", "get", "+1"],
  ["display", "get", "4294967296"], ["display", "get", "1", "--json", "--json"],
  ["space", "get", "18446744073709551616"], ["space", "get", " 1"], ["space", "get", "0x1"],
  ["space", "list", "--display", "--json"], ["space", "list", "--display", "1", "--all"],
  ["window", "get", "-1"], ["window", "get", "1.0"], ["window", "get", "4294967296"],
  ["window", "get", "42", "--fields"], ["window", "get", "--fields", "title"],
  ["window", "get", "42", "--fields", ""], ["window", "get", "42", "--fields", ",title"],
  ["window", "get", "42", "--fields", "title,"], ["window", "get", "42", "--fields", "id,,title"],
  ["window", "get", "42", "--fields", "id, id"], ["window", "get", "42", "--fields", "title,id,title"],
  ["window", "get", "42", "--fields", "title,unknown"], ["window", "get", "42", "--fields", "Title"],
  ["window", "get", "+42", "--fields", "title"], ["window", "get", "0", "--fields", "title"],
  ["window", "get", "4294967296", "--fields", "title"],
  ["window", "get", "42", "--json", "--fields", "title"], ["window", "get", "42", "--fields=title"],
  ["window", "get", "42", "--fields", "title", "--json", "--json"],
  ["window", "get", "42", "--fields", "title", "--fields", "id"],
  ["window", "list", "--fields", "title"], ["window", "list", "--display", "42", "--fields", "title"],
  ["window", "list", "--space", "42", "--fields", "title"], ["window", "focused", "--fields", "title"],
  ["display", "get", "42", "--fields", "id"], ["space", "get", "42", "--fields", "id"],
  ["window", "list", "--display", "4294967296"], ["window", "list", "--space", "18446744073709551616"],
  ["window", "list", "--all", "--display", "1"], ["window", "list", "--display", "1", "--all", "--json"],
  ["window", "list", "--space", "1", "--all"], ["window", "list", "--space", "1", "--display", "2"],
  ["command", "run", "text.insert", "literal", "--output"],
  ["command", "run", "text.insert", "", "--json"],
  ["command", "run", "shortcut.run", "--output", "--json"],
  ["command", "run", "open.app", "--switch-space"],
  ["command", "run", "open.url", "--app", "com.example.fixture"],
  ["command", "run", "open.app", "com.example.fixture", "--switch-space", "--switch-space"],
  ["command", "run", "mode.clear", "extra"],
  ["command", "run", "mode.clear", "--wrap"],
  ["command", "run", "space.next", "extra"],
  ["command", "run", "window.focus.last", "extra"],
  ["command", "run", "window.focus.last", "--wrap"],
  ["command", "run", "open.url", "https://example.com", "--app"],
  ["command", "run", "mode.set", "--json", "--json"],
  ["workflow", "run", "fixture", "--run-id", "not-a-uuid"],
  ["workflow", "run", "fixture", "--run-id", "--detach"],
  ["workflow", "run", "fixture", "--detach", "--detach"],
  ["workflow", "run", "fixture", "--run-id", chosenRunID.uuidString, "--run-id", chosenRunID.uuidString],
  ["command", "run", "shortcut.run", chosenRunID.uuidString, "--output", "--detach"],
  ["command", "run", "mode.set", "--detach"],
  ["command", "run", "text.insert", "--detach"],
  ["command", "run", "text.insert", "--detach", "--json"],
  ["command", "run", "text.insert", "--run-id"],
  ["command", "run", "text.insert", "--run-id", chosenRunID.uuidString],
  ["command", "run", "text.paste", "--run-id", "--json"],
  ["command", "run", "text.type", "--json", "--detach"],
  ["command", "run", "text.insert", "--json", "--json", "--detach"],
  ["run", "status"],
  ["run", "cancel", "not-a-uuid", "--json"],
  ["run", "status", chosenRunID.uuidString, "--detach"],
  ["run", "cancel", chosenRunID.uuidString, "--json", "--json"],
])
func invalidArgumentsPrintUsageWithoutConnecting(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.run(arguments)
  #expect(result.code == 2)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.hasPrefix("Usage:"))
}

@Test func commandDiscoveryAndParserStayAlignedOffline() throws {
  let fixture = try EndpointFixture()
  let help = try fixture.run(["--help"]).stdout
  #expect(help.contains(ServiceIPC.CommandID.allCases.map(\.rawValue).joined(separator: ", ")))
  let syntax = help.components(separatedBy: "kc command run ").dropFirst()
    .compactMap { $0.split(separator: "\n").first }

  for command in ServiceIPC.CommandID.allCases {
    if command.requiresArgument {
      let line = try #require(syntax
        .first { $0.prefix { $0 != " " }.split(separator: "|").contains(Substring(command.rawValue)) })
      #expect(line.contains(" <"))
      #expect(line.contains("--app ") == command.supportsApplicationBundleID)
    }
    let arguments = ["command", "run", command.rawValue]
      + (command.requiresArgument ? ["fixture"] : []) + ["--json"]
    let result = try fixture.runWithReply(arguments) { request in
      #expect(request.commandID == command.rawValue)
      #expect(request.commandArgument == (command.requiresArgument ? "fixture" : nil))
      #expect(request.method == "command.run")
      return .init(requestID: request.requestID, commandRun: .succeeded)
    }
    #expect(result.code == 0)
    #expect(try result.decode().commandRun == .succeeded)
  }
}

@Test(arguments: ["display", "space", "window"])
func invalidCurrentArgumentsPrintUsageWithoutConnecting(command: String) throws {
  let fixture = try EndpointFixture()
  let prefix = [command, "get"]
  let invalidOperands = [
    ["Current"], ["current", "42"], ["42", "current"], ["--json", "current"],
    ["current", "--json", "--json"], ["current", "--all"], ["current", "--json", "--help"],
    ["current", "--fields", "id"], ["current", "--fields", "id", "--json"],
    ["current", "--json", "--fields", "id"],
  ]
  for arguments in invalidOperands.map({ prefix + $0 }) + [
    [command, "list", "current"],
    [command, "list", "--display", "current"],
    [command, "list", "--space", "current"],
    [command, "list", "--window", "current"],
  ] {
    let result = try fixture.withListener { _ in try fixture.run(arguments) }
    #expect(result.code == 2)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.hasPrefix("Usage:"))
  }
}

@Test(arguments: ["display", "space"])
func invalidIndexArgumentsPrintUsageWithoutConnecting(command: String) throws {
  let fixture = try EndpointFixture()
  let invalidOperands = [
    ["index:"], ["index:0"], ["index:-1"], ["index:+1"], ["index:1.0"], ["index: 1"],
    ["index:0x1"], ["index:１"], ["index:4294967296"], ["Index:1"], ["index", "1"],
    ["--json", "index:1"], ["index:1", "--json", "--json"], ["index:1", "--fields", "id"],
  ]
  for operand in invalidOperands {
    let result = try fixture.withListener { _ in try fixture.run([command, "get"] + operand) }
    #expect(result.code == 2)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.hasPrefix("Usage:"))
  }
}

@Test(arguments: [
  ["window", "get", "index:1"], ["window", "get", "index:1", "--fields", "title"],
  ["display", "list", "index:1"], ["space", "list", "index:1"],
  ["display", "list", "--space", "index:1"], ["display", "list", "--window", "index:1"],
  ["space", "list", "--display", "index:1"], ["space", "list", "--window", "index:1"],
  ["window", "list", "--display", "index:1"], ["window", "list", "--space", "index:1"],
  ["space", "list", "--display", "index:1", "--fields", "id"],
])
func indicesAreRejectedOutsideDisplayAndSpaceGet(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.withListener { _ in try fixture.run(arguments) }
  #expect(result.code == 2)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.hasPrefix("Usage:"))
}

@Test(arguments: ["display", "space"])
func invalidOrderedArgumentsPrintUsageWithoutConnecting(command: String) throws {
  let fixture = try EndpointFixture()
  let invalidOperands = [
    ["First"], ["previous"], ["next:1"], ["prev", "1"], ["first", "last"],
    ["--json", "next"], ["last", "--json", "--json"], ["next", "--json", "--help"],
    ["prev", "--fields", "id"], ["first", "--fields", "id", "--json"],
  ]
  for operand in invalidOperands {
    let result = try fixture.withListener { _ in try fixture.run([command, "get"] + operand) }
    #expect(result.code == 2)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.hasPrefix("Usage:"))
  }
}

@Test(arguments: orderedSelectors)
func orderedSelectorsAreRejectedOutsideDisplayAndSpaceGet(selector: String) throws {
  let fixture = try EndpointFixture()
  for prefix in [
    ["window", "get"], ["display", "list"], ["space", "list"], ["window", "list"],
    ["display", "list", "--space"], ["display", "list", "--window"],
    ["space", "list", "--display"], ["space", "list", "--window"],
    ["window", "list", "--display"], ["window", "list", "--space"],
  ] {
    let result = try fixture.withListener { _ in try fixture.run(prefix + [selector, "--json"]) }
    #expect(result.code == 2)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.hasPrefix("Usage:"))
  }
  for arguments in [
    ["window", "get", selector, "--fields", "title"],
    ["space", "list", "--display", selector, "--fields", "id"],
  ] {
    let result = try fixture.withListener { _ in try fixture.run(arguments) }
    #expect(result.code == 2)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.hasPrefix("Usage:"))
  }
}

@Test(arguments: [
  ["display", "list", "--fields"], ["display", "list", "--fields", ""],
  ["display", "list", "--fields", "id,"], ["display", "list", "--fields", "id,,uuid"],
  ["display", "list", "--fields", "id,id"], ["display", "list", "--fields", "id, uuid"],
  ["display", "list", "--fields", "UUID"], ["display", "list", "--fields", "displayUUID"],
  ["display", "list", "--window", "+42", "--fields", "id"],
  ["display", "list", "--space", "18446744073709551616", "--fields", "id"],
  ["space", "list", "--display", "0", "--fields", "id"],
  ["space", "list", "--window", "4294967296", "--fields", "id"],
  ["space", "list", "--fields", "frame"], ["space", "list", "--fields", "id", "--display", "42"],
  ["window", "list", "--space", "42", "--all", "--fields", "id"],
  ["window", "list", "--all", "--fields", "isMinimized"],
  ["window", "list", "--json", "--all", "--fields", "id"],
  ["window", "list", "--all", "--json", "--fields", "id"],
  ["window", "list", "--fields", "id", "--json", "--json"],
  ["window", "list", "--fields", "id", "--fields", "app"], ["window", "list", "--fields=id"],
])
func invalidInventoryProjectionsPrintUsageWithoutConnecting(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.withListener { _ in try fixture.run(arguments) }
  #expect(result.code == 2)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.hasPrefix("Usage:"))
}

@Test(arguments: [
  (["display", "list", "--space"], "18446744073709551616", "--window"),
  (["display", "list", "--window"], "4294967296", "--space"),
  (["space", "list", "--window"], "4294967296", "--display"),
])
func invalidMembershipSelectorsPrintUsageOffline(prefix: [String], overflow: String, otherSelector: String) throws {
  let fixture = try EndpointFixture()
  for suffix in [
    [], ["--json"], [""], ["0"], ["-1"], ["+1"], ["1.0"], [" 1"], ["0x1"], [overflow],
    ["1", "--json", "--json"], ["1", prefix[2], "2"], ["1", otherSelector, "2"], ["1", "--all"],
  ] {
    let result = try fixture.run(prefix + suffix)
    #expect(result.code == 2)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.hasPrefix("Usage:"))
  }
  let misplacedJSON = try fixture.run(Array(prefix.prefix(2)) + ["--json", prefix[2], "1"])
  #expect(misplacedJSON.code == 2)
  #expect(misplacedJSON.stdout.isEmpty)
  #expect(misplacedJSON.stderr.hasPrefix("Usage:"))
}

@Test func offlineRequestsDoNotPretendToExecuteLocally() throws {
  let fixture = try EndpointFixture()
  for args in [
    ["status"], ["workflow", "run", "fixture"], ["command", "run", "window.focus.cycle-stack"],
    ["run", "status", chosenRunID.uuidString], ["run", "cancel", chosenRunID.uuidString],
    ["workflow", "run", "fixture", "--detach", "--run-id", chosenRunID.uuidString],
    ["display", "list"], ["space", "list"],
  ] + (nativeSelectors + currentQueries + indexQueries + orderedQueries + positionQueries).map(\.0) {
    let json = try fixture.run(args + ["--json"])
    #expect(json.code == 3)
    #expect(try json.decode().error == .unavailable)
    #expect(try json.decode().requestID == nil)
    let plain = try fixture.run(args)
    #expect(plain.code == 3)
    #expect(plain.stdout.isEmpty)
    #expect(plain.stderr.contains(ServiceIPC.Failure.unavailable.localizedDescription))
  }
}

@Test func statusAndDiscoveryUseTheLoadedSnapshot() throws {
  let fixture = try EndpointFixture()
  let row = ServiceIPC.WorkflowList.Row(
    configurationID: "config", groupID: "group", id: "exact id", name: "Saved workflow", isEnabled: false,
  )
  let list = ServiceIPC.WorkflowList(workflows: [row], isStale: true)
  var snapshot = loaded
  snapshot.remapping = .init(
    requested: true,
    tapEnabled: true,
    tabOptedIn: true,
    tabInactiveReason: nil,
    tabLastOutcome: .rejectedTarget
  )
  let server = try ServiceIPC.Server(at: fixture.endpoint, workflowList: { list }) { [snapshot] in snapshot }
  defer { server.stop() }

  let status = try fixture.run(["status", "--json"])
  #expect(status.code == 0)
  #expect(try status.decode().status == snapshot)
  #expect(try status.decode().requestID != nil)
  let json = try fixture.run(["workflow", "list", "--json"])
  #expect(json.code == 0)
  #expect(try json.decode().workflowList == list)
  let plain = try fixture.run(["workflow", "list"])
  #expect(plain.code == 0)
  #expect(plain.stdout == "exact id\tSaved workflow\tdisabled\n")
  #expect(plain.stderr.contains("last good workflow list"))

  let unsupported = try fixture.run([
    "command",
    "run",
    "open.file",
    "/tmp/a file.txt",
    "--app",
    "com.example.fixture",
    "--json"
  ])
  #expect(unsupported.code == 4)
  #expect(try unsupported.decode().error == .unsupportedMethod)
}

@Test func displayListPrintsServiceRowsAndPreservesJSONEnvelope() throws {
  let fixture = try EndpointFixture()
  let uuid = UUID(uuidString: "71A09DDE-36B0-4442-B159-813680B5CDE3")!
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

@Test func spaceListPrintsGroupedRowsWithUnknownFieldsBlankAndPreservesJSONEnvelope() throws {
  let fixture = try EndpointFixture()
  let displayUUID = UUID(uuidString: "71A09DDE-36B0-4442-B159-813680B5CDE3")!
  let spaceUUID = UUID(uuidString: "53CC565B-6BA1-46DC-B7BC-5071CF247A5A")!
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
func inventoryErrorsPreserveServiceFailureWithoutRetrying(command: String, queryFailure: ServiceIPC.Failure) throws {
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
func inventorySelectorsSendExactRequestsAndReuseInventoryOutput(arguments: [String], method: String) throws {
  let fixture = try EndpointFixture()
  let expectedIndex: UInt32? = switch method {
  case "display.at-index": 1
  case "space.at-index": .max
  default: nil
  }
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
  let expected = switch arguments[0] {
  case "display": "\(UInt32.max)\t\t0.0\t0.0\t1920.0\t1080.0\n"
  case "space": "Main\t\(UInt32.max)\t\t\(currentSpaceID)\t\(UInt64.max)\t\t\t\t\tfalse\n"
  default: "\(UInt32.max)\t42\tFixture\n"
  }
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
func inventoryProjectionsSendExactSelectorsAndPrintNoRowsForEmptyLists(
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

@Test func inventoryProjectionsPreserveDisplaySpaceIDOrderAndEmptyGroups() throws {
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
func inventoryProjectionsPrintFocusInRequestedColumnOrder(focusAvailable: Bool) throws {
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

@Test func inventoryProjectionsPrintOrderedJSONValuesAndPreserveTheEnvelope() throws {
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
func olderServiceRejectsIndexProjectionsWithoutFallback(failure: ServiceIPC.Failure) throws {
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

@Test func windowDetailsPreserveProjectionAndPlainFieldOrder() throws {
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
func windowDetailsRequestOnlyTheNamedFields(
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

@Test func windowDetailsPrintsMoveAndResizeCapabilities() throws {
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

@Test func olderServiceRejectsWindowDetailsWithoutFallback() throws {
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

@Test(arguments: nativeSelectors + currentQueries + indexQueries + orderedQueries + positionQueries)
func inventorySelectorsPreserveFailuresWithoutFallingBack(arguments: [String], method: String) throws {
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

@Test func windowFocusedStillUsesTheLegacyWindowList() throws {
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

@Test func olderServiceStillAcceptsUnfilteredWindowListAll() throws {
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

@Test func runRepliesPreserveOutcomesAndFailures() throws {
  let fixture = try EndpointFixture()
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { id throws(ServiceIPC.Failure) in
    switch id {
    case "exact id": .succeeded
    case "unchanged": .noOp
    case "denied": throw .accessibilityRequired
    default: throw .workflowNotFound
    }
  }, runCommand: { id, argument, bundleID, _ throws(ServiceIPC.Failure) in
    switch (id, argument, bundleID) {
    case (.openFile, "/tmp/a file.txt", "com.example.fixture"): .init(.succeeded)
    case (.openAppInSpace, "com.example.fixture", nil): .init(.succeeded)
    case (.insertText, "--output", nil): .init(.succeeded)
    case (.insertText, "--json", nil): .init(.succeeded)
    case (.nextWindowInSpace, nil, nil): .init(.noOp)
    case (.previousWindowInSpace, nil, nil): throw .commandFailed
    default: throw .invalidRequest
    }
  }) { loaded }
  defer { server.stop() }

  let workflow = try fixture.run(["workflow", "run", "exact id", "--json"])
  #expect(workflow.code == 0)
  #expect(try workflow.decode().workflowRun == .succeeded)
  let noOp = try fixture.run(["workflow", "run", "unchanged", "--json"])
  #expect(noOp.code == 0)
  #expect(try noOp.decode().workflowRun == .noOp)
  let command = try fixture.run([
    "command",
    "run",
    "open.file",
    "/tmp/a file.txt",
    "--app",
    "com.example.fixture",
    "--json"
  ])
  #expect(command.code == 0)
  #expect(try command.decode().commandRun == .succeeded)
  for args in [
    ["open.app", "com.example.fixture", "--switch-space"],
    ["open.app.in-space", "com.example.fixture"],
    ["text.insert", "--output"],
    ["text.insert", "--json"],
    ["text.insert", "--", "--json"],
  ] {
    let result = try fixture.run(["command", "run"] + args + ["--json"])
    #expect(result.code == 0)
    #expect(try result.decode().commandRun == .succeeded)
  }
  let literal = try fixture.run(["command", "run", "text.insert", "--", "--json"])
  #expect(literal.code == 0 && literal.stdout.isEmpty && literal.stderr.isEmpty)
  let silent = try fixture.run(["command", "run", "window.focus.next-in-space"])
  #expect(silent.code == 0)
  #expect(silent.stdout.isEmpty && silent.stderr.isEmpty)
  let commands = try fixture.run(["command", "list", "--json"])
  #expect(commands.code == 0)
  #expect(try commands.decode().commandList == ServiceIPC.CommandID.allCases.map(\.rawValue))

  for (args, expected) in [
    (["workflow", "run", "denied"], ServiceIPC.Failure.accessibilityRequired),
    (["workflow", "run", "exact"], .workflowNotFound),
    (["command", "run", "window.focus.previous-in-space"], .commandFailed),
    (["command", "run", "unknown.command"], .commandNotFound),
  ] {
    let json = try fixture.run(args + ["--json"])
    #expect(json.code == 4)
    #expect(try json.decode().error == expected)
    #expect(try json.decode().requestID != nil)
    let plain = try fixture.run(args)
    #expect(plain.code == 4)
    #expect(plain.stdout.isEmpty)
    #expect(plain.stderr.contains(expected.localizedDescription))
  }
}

@Test func replyTimeoutDoesNotCancelOrRetrySubmittedWork() throws {
  let fixture = try EndpointFixture()
  let calls = OSAllocatedUnfairLock(initialState: 0)
  let (release, continuation) = AsyncStream<Void>.makeStream()
  let finished = DispatchSemaphore(value: 0)
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { _ throws(ServiceIPC.Failure) in
    calls.withLock { $0 += 1 }
    for await _ in release { break }
    guard !Task.isCancelled else { throw .workflowFailed }

    finished.signal()
    return .succeeded
  }) { loaded }
  defer { server.stop() }
  defer { continuation.finish() }

  let result = try fixture.run(["workflow", "run", "fixture", "--run-id", chosenRunID.uuidString, "--json"])
  #expect(result.code == 4)
  #expect(try result.decode().error == .workflowOutcomeUnknown)
  #expect(try result.decode().requestID == chosenRunID)
  #expect(calls.withLock { $0 } == 1)
  #expect(finished.wait(timeout: .now()) == .timedOut)
  continuation.yield(())
  #expect(finished.wait(timeout: .now() + .seconds(2)) == .success)
  #expect(calls.withLock { $0 } == 1)
}

@Test func unexpectedReplyPayloadDoesNotReportSuccess() throws {
  for (arguments, expected) in [
    (["status"], ServiceIPC.Failure.invalidResponse),
    (["command", "run", "window.focus.cycle-stack"], .commandOutcomeUnknown),
  ] {
    let fixture = try EndpointFixture()
    let result = try fixture.runWithReply(arguments + ["--json"]) { request in
      .init(requestID: request.requestID, workflowRun: .succeeded)
    }
    #expect(result.code == 4)
    let response = try result.decode()
    #expect(response.error == expected)
    #expect(response.workflowRun == nil)
    if expected == .commandOutcomeUnknown {
      #expect(response.requestID != nil)
    }
  }
}

@Test func explicitRunIDsPreserveBlockingOutputAndAllowStatusLookup() throws {
  let fixture = try EndpointFixture()
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { _ in .noOp }, runCommand: { _, _, _, output in
    .init(.succeeded, output: output ? "shortcut output" : nil)
  }) { loaded }
  defer { server.stop() }

  let run = try fixture.run(["workflow", "run", "fixture", "--json", "--run-id", chosenRunID.uuidString])
  #expect(run.code == 0)
  let response = try run.decode()
  #expect(response.requestID == chosenRunID)
  #expect(response.workflowRun == .noOp)

  let status = try fixture.run(["run", "status", chosenRunID.uuidString, "--json"])
  #expect(status.code == 0)
  let statusResponse = try status.decode()
  #expect(statusResponse.requestID != nil && statusResponse.requestID != chosenRunID)
  #expect(statusResponse.run == .init(id: chosenRunID, state: .noOp))

  let cancel = try fixture.run(["run", "cancel", chosenRunID.uuidString])
  #expect(cancel.code == 0)
  #expect(cancel.stdout == "\(chosenRunID.uuidString)\tnoOp\n")
  #expect(cancel.stderr.isEmpty)

  let duplicate = try fixture.run([
    "workflow",
    "run",
    "fixture",
    "--detach",
    "--run-id",
    chosenRunID.uuidString,
    "--json"
  ])
  #expect(duplicate.code == 4)
  #expect(try duplicate.decode().error == .runIDAlreadyExists)
  #expect(try duplicate.decode().requestID == chosenRunID)

  for verb in ["status", "cancel"] {
    let missing = try fixture.run(["run", verb, UUID().uuidString, "--json"])
    #expect(missing.code == 4)
    #expect(try missing.decode().error == .runNotFound)
  }

  let output = try fixture.run(["command", "run", "shortcut.run", "fixture", "--output", "--run-id", UUID().uuidString])
  #expect(output.code == 0)
  #expect(output.stdout == "shortcut output")
  #expect(output.stderr.isEmpty)

  let detached = try fixture.run(["command", "run", "shortcut.run", "fixture", "--detach", "--json"])
  #expect(detached.code == 0)
  let detachedResponse = try detached.decode()
  #expect(try #require(detachedResponse.run).id == detachedResponse.requestID)
  #expect(detachedResponse.commandOutput == nil)
}

@Test(arguments: [
  (["workflow", "run", "fixture"], "workflow.run"),
  (["command", "run", "window.focus.cycle-stack"], "command.run"),
  (["command", "run", "open.url", "https://example.com", "--app", "com.example.fixture"], "command.run-in-app"),
  (["command", "run", "shortcut.run", "fixture", "--output"], "command.run-with-output"),
])
func olderServiceAcceptsDefaultRunsButRejectsExplicitRunIDs(arguments: [String], legacyMethod: String) throws {
  let fixture = try EndpointFixture()
  for explicitRunID in [false, true] {
    let flags = explicitRunID ? ["--run-id", chosenRunID.uuidString] : []
    let result = try fixture.runWithReply(arguments + flags + ["--json"]) { request in
      if explicitRunID {
        #expect(request.requestID == chosenRunID)
        #expect(request.method == "\(legacyMethod)-tracked")
      } else {
        #expect(request.method == legacyMethod)
      }

      // An older Service executes only the legacy methods.
      switch request.method {
      case "workflow.run":
        return .init(requestID: request.requestID, workflowRun: .succeeded)
      case "command.run", "command.run-in-app":
        return .init(requestID: request.requestID, commandRun: .succeeded)
      case "command.run-with-output":
        return .init(requestID: request.requestID, commandRun: .succeeded, commandOutput: "shortcut output")
      default:
        return .failed(.unsupportedMethod, requestID: request.requestID)
      }
    }
    let response = try result.decode()
    if explicitRunID {
      #expect(result.code == 4)
      #expect(response.error == .unsupportedMethod)
      #expect(response.requestID == chosenRunID)
    } else {
      #expect(result.code == 0)
      #expect(response.error == nil)
    }
  }
}

@Test func detachedRunCanBeCancelledByAnotherInvocation() throws {
  let fixture = try EndpointFixture()
  let (release, continuation) = AsyncStream<Void>.makeStream()
  let started = DispatchSemaphore(value: 0)
  let cancelled = DispatchSemaphore(value: 0)
  let server = try ServiceIPC.Server(at: fixture.endpoint, runWorkflow: { _ throws(ServiceIPC.Failure) in
    started.signal()
    for await _ in release { break }
    if Task.isCancelled {
      cancelled.signal()
      throw .runCancelled
    }
    return .succeeded
  }) { loaded }
  defer { server.stop() }
  defer { continuation.finish() }

  let detach = try fixture.run(["workflow", "run", "fixture", "--run-id", chosenRunID.uuidString, "--detach"])
  #expect(detach.code == 0)
  #expect(detach.stdout == "\(chosenRunID.uuidString)\trunning\n")
  #expect(detach.stderr.isEmpty)
  try #require(started.wait(timeout: .now() + .seconds(2)) == .success)

  let status = try fixture.run(["run", "status", chosenRunID.uuidString])
  #expect(status.code == 0)
  #expect(status.stdout == "\(chosenRunID.uuidString)\trunning\n")

  let cancel = try fixture.run(["run", "cancel", chosenRunID.uuidString, "--json"])
  #expect(cancel.code == 0)
  let response = try cancel.decode()
  #expect(response.requestID != nil && response.requestID != chosenRunID)
  let run = try #require(response.run)
  #expect(run.id == chosenRunID)
  #expect(run.state == .cancellationRequested || run.state == .cancelled)
  #expect(cancelled.wait(timeout: .now() + .seconds(2)) == .success)
}

@Test(arguments: [
  ["--", "--json"], ["--", "--detach"], ["--", "--run-id"], ["--output"], ["--", "--output"], ["--", "--"],
  ["--help"], ["-h"],
])
func textFlagOperandIsKeptSeparateFromRunSuffix(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let text = try #require(arguments.last)
  let server = try ServiceIPC.Server(
    at: fixture.endpoint,
    runCommand: { id, argument, _, _ throws(ServiceIPC.Failure) in
      guard id == .insertText, argument == text else { throw .invalidRequest }

      return .init(.succeeded)
    }
  ) { loaded }
  defer { server.stop() }

  let blocking = try fixture.run(["command", "run", "text.insert"] + arguments)
  #expect(blocking.code == 0)
  #expect(blocking.stdout.isEmpty && blocking.stderr.isEmpty)

  let blockingJSON = try fixture.run(["command", "run", "text.insert"] + arguments + ["--json"])
  #expect(blockingJSON.code == 0)
  #expect(try blockingJSON.decode().commandRun == .succeeded)

  // A wire fixture makes the detached operand assertion independent of when execution starts.
  let wireFixture = try EndpointFixture()
  let detached = try wireFixture.runWithReply(
    ["command", "run", "text.insert"] + arguments + ["--json", "--detach", "--run-id", chosenRunID.uuidString],
  ) { request in
    #expect(request.method == "command.run-detached")
    #expect(request.commandArgument == text)
    #expect(request.requestID == chosenRunID)
    return .init(requestID: request.requestID, run: .init(id: request.requestID, state: .running))
  }
  #expect(detached.code == 0)
  #expect(try detached.decode().run == .init(id: chosenRunID, state: .running))
}

@Test func ambiguousRepliesReportStableRunIDs() throws {
  for json in [false, true] {
    let fixture = try EndpointFixture()
    let flags = json ? ["--json"] : []
    let arguments = ["command", "run", "window.focus.cycle-stack", "--detach", "--run-id", chosenRunID.uuidString]
    let detached = try fixture.runWithReply(arguments + flags) { request in
      #expect(request.requestID == chosenRunID)
      return .init(requestID: request.requestID)
    }
    #expect(detached.code == 4)
    if json {
      #expect(try detached.decode().error == .commandOutcomeUnknown)
      #expect(try detached.decode().requestID == chosenRunID)
    } else {
      #expect(detached.stdout.isEmpty)
      #expect(detached.stderr == """
      \(ServiceIPC.Failure.commandOutcomeUnknown.localizedDescription)
      Run ID: \(chosenRunID.uuidString)
      Do not resubmit. Check with: kc run status \(chosenRunID.uuidString)

      """)
    }

    let cancel = try fixture.runWithReply(["run", "cancel", chosenRunID.uuidString] + flags) { request in
      #expect(request.requestID != chosenRunID)
      #expect(request.runID == chosenRunID)
      return .init(requestID: request.requestID)
    }
    #expect(cancel.code == 4)
    if json {
      #expect(try cancel.decode().error == .invalidResponse)
      #expect(try cancel.decode().requestID == nil)
      let object = try JSONSerialization.jsonObject(with: Data(cancel.stdout.utf8)) as? [String: Any]
      #expect(object?["runID"] as? String == chosenRunID.uuidString)
    } else {
      #expect(cancel.stdout.isEmpty)
      #expect(cancel.stderr.contains("Do not resubmit. Check with: kc run status \(chosenRunID.uuidString)"))
    }
  }
}

@Test func unknownOutcomeUsesGeneratedRunIDForLookup() throws {
  let fixture = try EndpointFixture()
  var submittedID: UUID?
  let result = try fixture.runWithReply(["command", "run", "window.focus.cycle-stack"]) { request in
    submittedID = request.requestID
    return .failed(.commandOutcomeUnknown, requestID: request.requestID)
  }
  let runID = try #require(submittedID).uuidString
  #expect(result.code == 4)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.contains("Do not resubmit. Check with: kc run status \(runID)\n"))

  let query = try fixture.runWithReply(["workflow", "list"]) { request in
    .failed(.responseTooLarge, requestID: request.requestID)
  }
  #expect(query.code == 4)
  #expect(query.stderr == ServiceIPC.Failure.responseTooLarge.localizedDescription + "\n")
}

@Test func shortcutOutputIsOptInAndKeepsEmptyOutputDistinctFromFailure() throws {
  let fixture = try EndpointFixture()
  let output = "  🧪\nsecond line"
  let server = try ServiceIPC.Server(
    at: fixture.endpoint,
    runCommand: { _, argument, _, includeOutput throws(ServiceIPC.Failure) in
      guard includeOutput else { return .init(.succeeded) }

      switch argument {
      case "text": return .init(.succeeded, output: output)
      case "empty": return .init(.succeeded, output: "")
      case "unavailable": return .init(.succeeded)
      default: throw .commandFailed
      }
    }
  ) { loaded }
  defer { server.stop() }

  let prefix = ["command", "run", "shortcut.run"]
  let normal = try fixture.run(prefix + ["text", "--json"])
  #expect(normal.code == 0)
  #expect(try normal.decode().commandRun == .succeeded)
  #expect(try normal.decode().commandOutput == nil)
  for (argument, expected) in [("text", output), ("empty", "")] {
    let plain = try fixture.run(prefix + [argument, "--output"])
    #expect(plain.code == 0)
    #expect(plain.stdout == expected)
    #expect(plain.stderr.isEmpty)
    let json = try fixture.run(prefix + [argument, "--output", "--json"])
    #expect(json.code == 0)
    #expect(try json.decode().commandRun == .succeeded)
    #expect(try json.decode().commandOutput == expected)
  }
  for (argument, expected) in [
    ("unavailable", ServiceIPC.Failure.shortcutOutputUnavailable), ("failed", .commandFailed),
  ] {
    let json = try fixture.run(prefix + [argument, "--output", "--json"])
    #expect(json.code == 4)
    #expect(try json.decode().error == expected)
    #expect(try json.decode().commandOutput == nil)
  }
}

@Test func interruptingTheClientLeavesSubmittedWorkRunning() throws {
  let fixture = try EndpointFixture()
  let (release, continuation) = AsyncStream<Void>.makeStream()
  let started = DispatchSemaphore(value: 0)
  let finished = DispatchSemaphore(value: 0)
  let server = try ServiceIPC.Server(at: fixture.endpoint, runCommand: { _, _, _, _ throws(ServiceIPC.Failure) in
    started.signal()
    for await _ in release { break }
    guard !Task.isCancelled else { throw .commandFailed }

    finished.signal()
    return .init(.succeeded)
  }) { loaded }
  defer { server.stop() }
  defer { continuation.finish() }

  let result = try fixture.run(["command", "run", "window.focus.cycle-stack", "--json"]) { process in
    #expect(started.wait(timeout: .now() + .seconds(3)) == .success)
    #expect(kill(process.processIdentifier, SIGINT) == 0)
  }
  #expect(result.reason == .uncaughtSignal)
  #expect(result.code == SIGINT)
  #expect(result.stdout.isEmpty && result.stderr.isEmpty)
  #expect(finished.wait(timeout: .now()) == .timedOut)
  continuation.yield(())
  #expect(finished.wait(timeout: .now() + .seconds(2)) == .success)
}

private final class BundleMarker: NSObject {}

private final class EndpointFixture {
  let endpoint: ServiceIPC.Endpoint

  init() throws {
    // Keep the path within sockaddr_un's limit even when SwiftPM uses a long build path.
    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "kc-" + UUID().uuidString.prefix(10))
    endpoint = .init(directory: directory)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700],
    )
  }

  deinit { try? FileManager.default.removeItem(at: endpoint.directory) }

  func runWithReply(
    _ arguments: [String], expectedWindowFields: [ServiceIPC.WindowField]? = nil, expectedIndex: UInt32? = nil,
    expectedSelector: String? = nil,
    reply: (ServiceIPC.Request) throws -> ServiceIPC.Response,
  ) throws -> Result {
    try runWithWireReply(arguments) { bytes in
      if let expectedWindowFields {
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["protocolVersion", "requestID", "method", "windowID", "fields"])
        #expect(object["fields"] as? [String] == expectedWindowFields.map(\.rawValue))
      }
      if let expectedIndex {
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["protocolVersion", "requestID", "method", "index"])
        #expect(object["index"] as? UInt32 == expectedIndex)
      }
      if let expectedSelector {
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["protocolVersion", "requestID", "method", "selector"])
        #expect(object["selector"] as? String == expectedSelector)
      }
      return try reply(JSONDecoder().decode(ServiceIPC.Request.self, from: bytes))
    }
  }

  func runWithInventoryReply(
    _ arguments: [String], reply: (ServiceIPC.InventoryProjectionRequest) throws -> ServiceIPC.Response,
  ) throws -> Result {
    try runWithWireReply(arguments) { bytes in
      let request = try JSONDecoder().decode(ServiceIPC.InventoryProjectionRequest.self, from: bytes)
      #expect(request.method == "inventory.project")
      return try reply(request)
    }
  }

  private func runWithWireReply(
    _ arguments: [String], reply: (Data) throws -> ServiceIPC.Response,
  ) throws -> Result {
    try withListener { listener in
      try run(arguments) { _ in
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        try #require(poll(&ready, 1, 2000) == 1)
        let client = accept(listener, nil, nil)
        try #require(client >= 0)
        defer { close(client) }
        try ServiceIPC.Socket.configure(client)
        let deadline = DispatchTime.now() + .seconds(2)
        let bytes = try ServiceIPC.Socket.receive(client, deadline: deadline)
        try ServiceIPC.Socket.send(reply(bytes), to: client, deadline: deadline)
      }
    }
  }

  func withListener<Result>(_ body: (Int32) throws -> Result) throws -> Result {
    let listener = try ServiceIPC.Socket.open()
    defer { close(listener) }
    try #require(ServiceIPC.Socket.withAddress(endpoint.socket) { bind(listener, $0, $1) } == 0)
    defer { try? FileManager.default.removeItem(at: endpoint.socket) }
    try #require(listen(listener, 1) == 0)

    let result = try body(listener)
    // Detect any unexpected connection, including a retry or fallback to an older method.
    var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
    #expect(poll(&ready, 1, 0) == 0)
    return result
  }

  func run(_ arguments: [String], afterLaunch: (Process) throws -> Void = { _ in }) throws -> Result {
    let process = Process()
    process.executableURL = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appending(path: "kc")
    process.environment = ProcessInfo.processInfo.environment
      .merging(["KC_SOCKET_DIRECTORY": endpoint.directory.path]) {
        _, fixturePath in fixturePath
      }
    process.arguments = arguments
    let stdoutURL = endpoint.directory.appending(path: "stdout")
    let stderrURL = endpoint.directory.appending(path: "stderr")
    try Data().write(to: stdoutURL)
    try Data().write(to: stderrURL)
    let stdout = try FileHandle(forWritingTo: stdoutURL)
    defer { try? stdout.close() }
    let stderr = try FileHandle(forWritingTo: stderrURL)
    defer { try? stderr.close() }
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    do {
      try afterLaunch(process)
    } catch {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
      throw error
    }
    process.waitUntilExit()
    return Result(
      code: process.terminationStatus, reason: process.terminationReason,
      stdout: String(decoding: try Data(contentsOf: stdoutURL), as: UTF8.self),
      stderr: String(decoding: try Data(contentsOf: stderrURL), as: UTF8.self),
    )
  }

  struct Result {
    let code: Int32
    let reason: Process.TerminationReason
    let stdout: String
    let stderr: String

    func decode() throws -> ServiceIPC.Response {
      #expect(stderr.isEmpty)
      #expect(stdout.split(separator: "\n", omittingEmptySubsequences: false).count == 2)
      let response = try JSONDecoder().decode(ServiceIPC.Response.self, from: Data(stdout.utf8))
      #expect(response.protocolVersion == ServiceIPC.protocolVersion)
      return response
    }
  }
}
