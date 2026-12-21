import Darwin
import Dispatch
import Foundation
import os
@testable import ServiceIPC
import Testing

@Test(arguments: [
  [], ["status"], ["window"], ["display"], ["space"], ["workflow"], ["command"], ["run"],
  ["window", "list"], ["display", "list"], ["space", "list"], ["workflow", "list"], ["command", "list"],
  ["window", "get"], ["display", "get"], ["space", "get"], ["window", "focused"],
  ["workflow", "run"], ["command", "run"], ["run", "status"], ["run", "cancel"],
] + currentQueries.map(\.0) + orderedQueries.map(\.0) + positionQueries.map(\.0), ["--help", "-h"])
func `help is available offline`(topic: [String], flag: String) throws {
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
func `invalid arguments print usage without connecting`(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.run(arguments)
  #expect(result.code == 2)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.hasPrefix("Usage:"))
}

@Test func `command discovery and parser stay aligned offline`() throws {
  let fixture = try EndpointFixture()
  let help = try fixture.run(["--help"]).stdout
  #expect(help.contains(ServiceIPC.CommandID.allCases.map(\.rawValue).joined(separator: ", ")))
  let syntax = help.components(separatedBy: "kc command run ")
    .dropFirst()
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
func `invalid current arguments print usage without connecting`(command: String) throws {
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
func `invalid index arguments print usage without connecting`(command: String) throws {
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
func `indices are rejected outside display and space get`(arguments: [String]) throws {
  let fixture = try EndpointFixture()
  let result = try fixture.withListener { _ in try fixture.run(arguments) }
  #expect(result.code == 2)
  #expect(result.stdout.isEmpty)
  #expect(result.stderr.hasPrefix("Usage:"))
}

@Test(arguments: ["display", "space"])
func `invalid ordered arguments print usage without connecting`(command: String) throws {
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
func `ordered selectors are rejected outside display and space get`(selector: String) throws {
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
func `invalid inventory projections print usage without connecting`(arguments: [String]) throws {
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
func `invalid membership selectors print usage offline`(
  prefix: [String],
  overflow: String,
  otherSelector: String,
) throws {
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

@Test func `offline requests do not pretend to execute locally`() throws {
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

@Test func `status and discovery use the loaded snapshot`() throws {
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
    tabLastOutcome: .rejectedTarget,
  )
  let server = try ServiceIPC.Server(at: fixture.endpoint, workflowList: { list }, status: { [snapshot] in snapshot })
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
    "--json",
  ])
  #expect(unsupported.code == 4)
  #expect(try unsupported.decode().error == .unsupportedMethod)
}
