import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor @Test(arguments: [
  "global",
  "otherApp",
  "otherMode",
  "later",
  "earlier",
  "otherPrefix",
  "disabled",
  "noLayout"
])
func `workspace preview preserves physical sides scope mode and exact write order`(_ scenario: String) throws {
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let mode = LegacyJSON(#"[{"id":"work","name":"Work","isEnabled":false}]"#)
  let rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.app"]}"#)
  func workspace(_ id: String, _ modifiers: String) -> ConfigurationDocument.CommandRow {
    .init(
      id: id,
      name: id,
      isEnabled: false,
      kind: "bundledCommand",
      content: .unsupported,
      legacyPayload: LegacyJSON(
        #"{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":[\#(modifiers)]}}}}}"#
      )
    )
  }
  let trigger = LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"a"},{"key":"p","modifiers":["fn"]}]}}"#)
  var source = ConfigurationDocument.Group(
    id: "source",
    name: "Source",
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [.init(
      id: "toggle",
      name: "Toggle",
      isEnabled: scenario != "disabled",
      commands: [workspace("first", #""@","r@""#), workspace("second", #""~""#)],
      trigger: trigger
    )],
    rule: rule
  )
  source.userModes = mode
  let prefix = scenario == "otherPrefix" ? "b" : "a"
  let saved =
    LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"\#(prefix)"},{"key":"p","modifiers":["fn","@"]}]}}"#)
  var peer = ConfigurationDocument.Group(
    id: "peer",
    name: "Peer",
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [.init(
      id: "saved",
      name: "Saved",
      isEnabled: true,
      commands: [],
      trigger: saved
    )],
    rule: rule
  )
  peer.userModes = mode
  if scenario == "global" { peer.rule = nil; peer.userModes = nil }
  if scenario == "otherApp" { peer.rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.other"]}"#) }
  if scenario == "otherMode" { peer.userModes = LegacyJSON(#"[{"id":"other","name":"Work","isEnabled":false}]"#) }
  let config = ConfigurationDocument.Configuration(
    id: "config",
    name: "Fixture",
    groups: scenario == "earlier" ? [peer, source] : [source, peer]
  )
  var warnings = [String]()
  config
    .reviewLegacyKeyboardClaims(layout: scenario == "noLayout" ? nil : layout, registrations: { _ in
      [] }) { _, workflow, reason in
        if workflow != nil { warnings.append(reason) }
    }
  if ["disabled", "noLayout"].contains(scenario) {
    #expect(warnings.isEmpty)
    return
  }
  #expect(warnings.count == (scenario == "later" ? 1 : 2))
  #expect(warnings.allSatisfy { $0.contains("a → Fn + ") && $0.contains("example.app") && $0.contains("Work (work)") })
  #expect(warnings.contains { $0.contains("Right Command + p") && !$0.contains("Peer") })
  #expect(warnings.contains { $0.contains("Left Command + p") && $0.contains("Peer › Saved") } == ["global", "earlier"]
    .contains(scenario))
}

@MainActor @Test(arguments: [
  "same",
  "disabled",
  "differentScope",
  "broader",
  "mode",
  "right",
  "partial",
  "noLayout",
  "unresolved"
])
func `keyboard import preview compares complete physical claims and preserves missing scopes`(
  _ scenario: String
) throws {
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let first = LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["@"]}]}}"#)
  let second = switch scenario {
  case "right": LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["r@"]}]}}"#)
  case "partial": LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["@"]},{"key":"any"}]}}"#)
  case "unresolved": LegacyJSON(
      #"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["@"]},{"key":"unknown fixture key"}]}}"#
    )
  default: first
  }
  func group(_ id: String, _ trigger: LegacyJSON, _ ids: String) -> ConfigurationDocument.Group {
    .init(
      id: id,
      name: id,
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [.init(
        id: id,
        name: id,
        isEnabled: id != "last" || scenario != "disabled",
        commands: [],
        trigger: trigger
      )],
      rule: LegacyJSON(#"{"allowedBundleIdentifiers":[\#(ids)]}"#)
    )
  }
  let earlier = group("first", first, scenario == "broader" ? #""example.app""# : #""example.app","example.missing""#)
  var later = group(
    "last",
    second,
    scenario == "differentScope" ? #""example.app""# : #""example.missing","example.app""#
  )
  if scenario == "mode" { later.userModes = LegacyJSON(#"["mode"]"#) }
  let config = ConfigurationDocument.Configuration(id: "config", name: "Fixture", groups: [earlier, later])
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  let before = try encoder.encode(config)
  var warnings = [String](), conflicts = [String]()
  config.reviewLegacyKeyboardClaims(layout: scenario == "noLayout" ? nil : layout, registrations: { id in
    guard id == "example.app" else { return [] }

    let url = URL(filePath: "/Applications/Fixture.app", directoryHint: .isDirectory)
    return [.init(
      url: url,
      info: ["CFBundleIdentifier": id],
      executable: url.appendingPathComponent("Contents/MacOS/Fixture")
    )]
  }) { group, workflow, reason in
    if let workflow {
      #expect(reason.contains(scenario == "unresolved" ? "unknown fixture key" : "last › last"))
      conflicts.append(workflow.id)
    } else {
      #expect(reason.contains("1 of 2") && reason.contains("example.missing"))
      warnings.append(group.id)
    }
  }
  #expect(conflicts == (scenario == "unresolved" ? ["last"] : ["same", "broader"].contains(scenario) ? ["first"] : []))
  #expect(warnings ==
    (scenario == "broader" ? ["last"] : ["disabled", "differentScope"].contains(scenario) ? ["first"] : [
      "last",
      "first"
    ]))
  #expect(try encoder.encode(config) == before)
}

@Test(arguments: [
  "exact",
  "moved",
  "missing",
  "duplicate",
  "wrongID",
  "metadata",
  "disabled",
  "openURL",
  "hide",
  "webApp",
  "missingHost"
])
func `import preview reports only verified alternative destinations without changing the command`(
  _ scenario: String
) throws {
  typealias Registration = GuardedApplicationLaunch.Registration
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let web = ["webApp", "missingHost"].contains(scenario)
  let id = web ? "\(host).\(uuid)" : "example.fixture"
  let saved = "/Applications/Original.app"
  let url = URL(filePath: scenario == "exact" ? saved : "/Applications/Moved.app", directoryHint: .isDirectory)
  let command = Command.Application(
    action: scenario == "hide" ? .hide : .open,
    application: .init(bundleIdentifier: id, bundleName: "Fixture", path: saved)
  )
  let row = ConfigurationDocument.CommandRow(
    id: "app",
    name: "Fixture",
    isEnabled: scenario != "disabled",
    kind: nil,
    content: scenario == "openURL" ? .open(.init(
      application: command.application,
      path: "https://example.invalid"
    )) : .application(command)
  )
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  let before = try encoder.encode(row)
  let issue = row.applicationDestinationIssue { identifier in
    #expect(scenario != "disabled")
    if identifier == host {
      let template = URL(filePath: "/System/Applications/Host.app", directoryHint: .isDirectory)
      return scenario == "missingHost" ? [] : [Registration(
        url: template,
        info: ["CFBundleIdentifier": host],
        executable: template.appendingPathComponent("Contents/MacOS/Host")
      )]
    }
    var info: [String: Any] = ["CFBundleIdentifier": scenario == "wrongID" ? "example.other" : id]
    if web {
      info["LSTemplateApplication"] = true
      info["LSTemplateApplicationParameters"] = ["CFBundleIdentifier": host, "TemplateAppUUID": uuid]
    }
    let executable = web || scenario == "metadata" ? nil : url.appendingPathComponent("Contents/MacOS/Fixture")
    return Array(
      repeating: Registration(url: url, info: info, executable: executable),
      count: scenario == "missing" ? 0 : scenario == "duplicate" ? 2 : 1
    )
  }
  #expect(try encoder.encode(row) == before)
  if scenario == "exact" || scenario == "disabled" {
    #expect(issue == nil)
  } else {
    let reason = try #require(issue)
    #expect(reason.contains(saved) && reason.contains(id))
    #expect(reason.contains(url.path) == ["moved", "openURL", "hide", "webApp"].contains(scenario))
  }
}

@Test(arguments: ["metadata", "directory", "notExecutable", "executable"])
@MainActor func `saved web destinations cannot use a metadata-only native bundle`(_ scenario: String) async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let app = root.appending(path: "Fixture.app")
  let binary = app.appending(path: "Contents/MacOS/Inert")
  try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
  let identifier = "com.kagi.kagimacOS.WebApp.fixture"
  let info = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL", "CFBundleExecutable": "Inert"]
  try PropertyListEncoder().encode(info).write(to: app.appending(path: "Contents/Info.plist"))
  if scenario == "directory" {
    try FileManager.default.createDirectory(at: binary, withIntermediateDirectories: false)
  } else if scenario != "metadata" {
    try Data().write(to: binary)
    try FileManager.default.setAttributes(
      [.posixPermissions: scenario == "executable" ? 0o700 : 0o600],
      ofItemAtPath: binary.path
    )
  }
  let source = #"""
  [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Group","workflows":[{"id":"w","name":"Open",\#
  "execution":"serial","commands":[
    {"openCommand":{"application":{"bundleIdentifier":"\#(identifier)","bundleName":"Fixture","displayName":"Fixture",\#
  "path":"\#(app.path)"},"path":"https://example.invalid","meta":{"id":"o","name":"Open","enabled":true}}}
  ]}]}]}]
  """#
  let url = root.appending(path: "fixture.json")
  try Data(source.utf8).write(to: url)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let workflow = try #require(draft.document.file?.configurations[0].groups[0].workflows[0])
  #expect(Bundle(url: app)?.bundleIdentifier == identifier)
  #expect((GuardedApplicationLaunch.Registration(url: app).bundleExecutable != nil) == (scenario == "executable"))
  #expect((workflow.originalOpenDestination != nil) == (scenario == "executable"))
}

@Test(arguments: [
  "active",
  "inactive",
  "staleDesktop",
  "staleMode",
  "first",
  "second",
  "failedTap",
  "launch",
  "timeout",
  "missing",
  "changedKey",
  "submit"
])
@MainActor func `mode pair never falls back after a partial press`(_ scenario: String) async throws {
  typealias App = GuardedApplicationLaunch
  func key(_ id: String, _ label: String) -> String {
    #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"keyboardShortcuts":[{"key":"\#(label)","modifiers":["$","^","~",\#
    "@"]}],"iterations":1}}},"meta":{"id":"\#(id)","name":"","enabled":true}}}
    """#
  }
  let label = scenario == "submit" ? "↩" : "2"
  let apps = ["One", "Two", "Three"].map { name in
    #"""
    {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"example.\#(name)",\#
    "bundleName":"\#(name)","displayName":"\#(name)","path":"/Applications/\#(name).app"},"meta":{"id":"\#(name)",\#
    "name":"","enabled":true},"modifiers":["onlyIfNotRunning"]}}
    """#
  }
  let rows = [key("a", label), key("b", scenario == "changedKey" ? "3" : label)] + apps
  let source = #"""
  [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group","workflows":[{"id":"w","name":"Workflow",\#
  "execution":"serial","commands":[\#(rows.joined(separator: ","))]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let workflow = try #require(imported.document.file?.configurations[0].groups[0].workflows[0])
  let generation = UUID()
  var active = scenario.hasPrefix("stale") ? UUID() : generation
  let enabled = !["inactive", "staleDesktop"].contains(scenario)
  var events: [String] = []
  var running: [App.Process] = []
  let result = try await App.dispatch(
    workflow,
    layout: .current(),
    enabled: enabled,
    generation: generation,
    current: { $0 == enabled ? active : nil },
    registrations: { id in
      if scenario == "missing", id == "example.Three" { return [] }
      let path = URL(
        fileURLWithPath: "/Applications/\(id.dropFirst(8)).app",
        isDirectory: true
      )
      return [.init(
        url: path,
        info: ["CFBundleIdentifier": id],
        executable: path.appendingPathComponent("Contents/MacOS/App")
      )]
    },
    running: { _ in running },
    deadline: .now + .seconds(5),
    tap: { _ in
      events.append("tap")
      if scenario == (events.count == 1 ? "first" : "second") { active = UUID() }
      return scenario != "failedTap"
    }, launchAndWait: { path, _, _ in
      let name = path.deletingPathExtension().lastPathComponent
      events.append(name)
      if scenario == "launch" { active = UUID() }
      if scenario == "timeout" { return nil }
      let process = App.Process(
        pid: Int32(events.count),
        launched: Date(),
        identifier: "example.\(name)",
        wrapper: path,
        executable: path.appendingPathComponent("Contents/MacOS/App")
      )
      running.append(process)
      return process
    }
  )
  #expect(result == (scenario == "active" ? .completed : scenario == "inactive" ? .desktop : .stopped))
  let expected: [String] = switch scenario {
  case "active": ["tap", "tap", "One", "Two", "Three"]
  case "first", "failedTap": ["tap"]
  case "second": ["tap", "tap"]
  case "launch", "timeout": ["tap", "tap", "One"]
  default: []
  }
  #expect(events == expected)
}

@Test(arguments: [false, true])
func `executable identity resolves the base URL without accepting another path or process`(web: Bool) throws {
  typealias App = GuardedApplicationLaunch
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let id = web ? "\(host).\(uuid)" : "example.fixture"
  let wrapper = URL(filePath: "/Applications/Fixture.app", directoryHint: .isDirectory)
  let template = URL(filePath: "/Applications/Host.app", directoryHint: .isDirectory)
  let directory = (web ? template : wrapper).appendingPathComponent("Contents/MacOS", isDirectory: true)
  let relative = try #require(URL(string: "Fixture", relativeTo: directory))
  let absolute = directory.appendingPathComponent("Fixture")
  func identity(_ executable: URL) -> App? {
    App(identifier: id, savedURL: wrapper) { identifier in
      if web, identifier == id {
        return [.init(url: wrapper, info: [
          "CFBundleIdentifier": id,
          "LSTemplateApplication": true,
          "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid]
        ], executable: nil)]
      }
      return [.init(url: web ? template : wrapper, info: ["CFBundleIdentifier": identifier], executable: executable)]
    }
  }
  let target = try #require(identity(relative))
  #expect(target == identity(absolute))
  let date = Date()
  func process(_ executable: URL, launched: Date) -> App.Process {
    .init(pid: 10, launched: launched, identifier: id, wrapper: wrapper, executable: executable)
  }
  let returned = process(absolute, launched: date)
  #expect(target.matches(returned, running: [returned]))
  #expect(target.matches(returned, running: [process(relative, launched: date)]))
  #expect(!target.matches(returned, running: [process(relative, launched: date.addingTimeInterval(1))]))
  let other = try #require(URL(
    string: "Fixture",
    relativeTo: directory.appendingPathComponent("Other", isDirectory: true)
  ))
  #expect(identity(other) == nil)
  let wrong = process(other, launched: date)
  #expect(!target.matches(wrong, running: [wrong]))
}

@Test(arguments: [
  "valid",
  "host",
  "sibling",
  "moved",
  "otherExecutable",
  "reusedPID",
  "missing",
  "duplicate",
  "wrongUUID",
  "wrongHost",
  "numericMarker",
  "duplicateWrapper",
  "duplicateHost",
  "noExecutable",
  "savedPath"
])
func `web app identity requires a unique wrapper and process generation`(_ scenario: String) throws {
  typealias App = GuardedApplicationLaunch
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let id = "\(host).\(uuid)"
  let wrapper = URL(fileURLWithPath: "/Applications/One.app", isDirectory: true)
  let other = URL(fileURLWithPath: "/Applications/Two.app", isDirectory: true)
  let template = URL(fileURLWithPath: "/System/Applications/Host.app", isDirectory: true)
  let executable = template.appendingPathComponent("Contents/MacOS/Host")
  let identity = App(identifier: id, savedURL: scenario == "savedPath" ? other : wrapper) { identifier in
    if identifier == host {
      return Array(
        repeating: .init(
          url: template,
          info: ["CFBundleIdentifier": host],
          executable: scenario == "noExecutable" ? nil : executable
        ),
        count: scenario == "duplicateHost" ? 2 : 1
      )
    }
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "LSTemplateApplication": scenario == "numericMarker" ? NSNumber(value: 1) : NSNumber(value: true),
      "LSTemplateApplicationParameters": [
        "CFBundleIdentifier": scenario == "wrongHost" ? "other" : host,
        "TemplateAppUUID": scenario == "wrongUUID" ? UUID().uuidString : uuid
      ],
    ]
    return Array(
      repeating: .init(url: wrapper, info: info, executable: nil),
      count: scenario == "duplicateWrapper" ? 2 : 1
    )
  }
  if ["wrongUUID", "wrongHost", "numericMarker", "duplicateWrapper", "duplicateHost", "noExecutable", "savedPath"]
    .contains(scenario) {
    #expect(identity == nil)
    return
  }
  let verified = try #require(identity)
  let date = Date()
  let sibling = App.Process(
    pid: 12,
    launched: date,
    identifier: "\(host).\(UUID().uuidString)",
    wrapper: other,
    executable: executable
  )
  let result = App.Process(
    pid: 11,
    launched: date,
    identifier: scenario == "host" ? host : scenario == "sibling" ? sibling.identifier : id,
    wrapper: scenario == "moved" ? other : wrapper,
    executable: scenario == "otherExecutable" ? other : executable
  )
  var running = [sibling]
  if scenario != "missing" { running.append(result) }
  if scenario == "duplicate" { running.append(.init(
    pid: 13,
    launched: date,
    identifier: id,
    wrapper: wrapper,
    executable: executable
  )) }
  if scenario == "reusedPID" { running[1] = .init(
    pid: 11,
    launched: date.addingTimeInterval(1),
    identifier: id,
    wrapper: wrapper,
    executable: executable
  ) }
  #expect(verified.matches(result, running: running) == (scenario == "valid"))
}

@Test(arguments: [
  "stable",
  "outside",
  "excluded",
  "global",
  "incomplete",
  "duplicate",
  "restarted",
  "moved",
  "otherHost",
  "otherWrapper",
  "unregistered"
])
func `scoped web app checks the pinned instance again after the menu`(_ scenario: String) {
  typealias App = GuardedApplicationLaunch
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let id = "\(host).\(uuid)"
  let other = "\(host).\(UUID().uuidString)"
  let wrapper = URL(filePath: "/Applications/Fixture.app", directoryHint: .isDirectory)
  let template = URL(filePath: "/System/Applications/Host.app", directoryHint: .isDirectory)
  let executable = template.appendingPathComponent("Contents/MacOS/Host")
  let info: [String: Any] = [
    "CFBundleIdentifier": id,
    "LSTemplateApplication": true,
    "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid]
  ]
  let route = ConfigurationFile.ImportedKeyboardRoute(
    keys: [],
    bundleIdentifier: scenario == "global" ? nil : other,
    additionalBundleIdentifiers: ["outside", "global"]
      .contains(scenario) ? nil : [id],
    excludedBundleIdentifiers: scenario == "excluded" ? [id] : nil
  )
  let date = Date()
  let pinned = App.Process(pid: 11, launched: date, identifier: id, wrapper: wrapper, executable: executable)
  func current(afterMenu: Bool) -> Bool {
    let change = afterMenu ? scenario : ""
    return pinned.matchesWebAppScope(route, registrations: { identifier in
      if identifier == host {
        let binary = change == "otherHost" ? template.appendingPathComponent("Contents/MacOS/Other") : executable
        return [.init(url: template, info: ["CFBundleIdentifier": host], executable: binary)]
      }
      guard identifier == id, change != "unregistered" else { return [] }

      return [.init(url: change == "moved" ? template : wrapper, info: info, executable: nil)]
    }, running: { ids in
      #expect(ids == [id])
      switch change {
      case "incomplete": return nil
      case "duplicate": return [pinned, pinned]
      case "restarted": return [.init(
          pid: 11,
          launched: date.addingTimeInterval(1),
          identifier: id,
          wrapper: wrapper,
          executable: executable
        )]
      case "otherWrapper": return [.init(
          pid: 11,
          launched: date,
          identifier: other,
          wrapper: wrapper,
          executable: executable
        )]
      default: return [pinned]
      }
    })
  }
  let menu = current(afterMenu: false)
  #expect(menu == !["outside", "excluded", "global"].contains(scenario))
  #expect((menu && current(afterMenu: true)) == (scenario == "stable"))
}

@Test(arguments: [
  "open",
  "background",
  "peek",
  "running",
  "ambiguous",
  "wrong",
  "timeout",
  "expired",
  "stale",
  "reenabled",
  "missing",
  "reused",
  "duplicate",
  "changedRegistration",
  "noGuard",
  "foregroundPeek",
  "unavailable"
])
@MainActor func `guarded launch verifies the press and completed process`(_ scenario: String) async throws {
  typealias App = GuardedApplicationLaunch
  let peek = ["peek", "foregroundPeek", "wrong", "timeout"].contains(scenario)
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let id = peek ? "example.native" : "\(host).\(uuid)"
  let wrapper = URL(fileURLWithPath: "/Applications/One.app", isDirectory: true)
  let template = URL(fileURLWithPath: "/System/Applications/Host.app", isDirectory: true)
  let executable = (peek ? wrapper : template).appendingPathComponent("Contents/MacOS/Host")
  var ambiguous = false
  func registrations(_ identifier: String) -> [App.Registration] {
    if peek || identifier == host {
      return [.init(url: peek ? wrapper : template, info: ["CFBundleIdentifier": identifier], executable: executable)]
    }
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid]
    ]
    return Array(repeating: .init(url: wrapper, info: info, executable: nil), count: ambiguous ? 2 : 1)
  }
  let app = try #require(App(identifier: id, savedURL: wrapper, registrations: registrations))
  ambiguous = scenario == "ambiguous"
  let background = scenario == "background" || (peek && scenario != "foregroundPeek")
  var command = Command.Application(
    action: peek ? .peek : .open,
    application: .init(bundleIdentifier: id, bundleName: "One", path: wrapper.path),
    modifiers: scenario == "noGuard" ? [] : [.onlyIfNotRunning]
  )
  if background { command.modifiers.insert(.background) }
  let process = App.Process(pid: 12, launched: Date(), identifier: id, wrapper: wrapper, executable: executable)
  var processes = scenario == "running" ? [process] : []
  let generation = UUID()
  var active = scenario == "stale" ? UUID() : generation
  var launches = 0
  let deadline = ContinuousClock.now + .seconds(scenario == "expired" ? -1 : 5)
  let accepted = try await app.press(
    command,
    generation: generation,
    current: { active },
    registrations: registrations,
    running: { scenario == "unavailable" ? nil : processes },
    deadline: deadline
  ) { url, activates, limit in
    launches += 1
    #expect(url == wrapper && activates == !background && limit == deadline)
    if scenario == "reenabled" { active = UUID() }
    if scenario == "changedRegistration" { ambiguous = true }
    if scenario != "missing" { processes = [process] }
    if scenario == "duplicate" { processes.append(process) }
    if scenario == "timeout" { return nil }
    if scenario == "wrong" { return .init(
      pid: 13,
      launched: Date(),
      identifier: "other",
      wrapper: wrapper,
      executable: executable
    ) }
    if scenario == "reused" { return .init(
      pid: 12,
      launched: process.launched.addingTimeInterval(-1),
      identifier: id,
      wrapper: wrapper,
      executable: executable
    ) }
    return process
  }
  #expect(accepted == ["open", "background", "peek", "running"].contains(scenario))
  let skipped = ["running", "ambiguous", "expired", "stale", "noGuard", "foregroundPeek", "unavailable"]
  #expect(launches == (skipped.contains(scenario) ? 0 : 1))
}
