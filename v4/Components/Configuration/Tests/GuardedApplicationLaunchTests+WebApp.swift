import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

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
  "savedPath",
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
  let identity = webIdentity(scenario, uuid: uuid, wrapper: wrapper, other: other, template: template)
  if invalidRegistrations.contains(scenario) {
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
    executable: executable,
  )
  let result = App.Process(
    pid: 11,
    launched: date,
    identifier: scenario == "host" ? host : scenario == "sibling" ? sibling.identifier : id,
    wrapper: scenario == "moved" ? other : wrapper,
    executable: scenario == "otherExecutable" ? other : executable,
  )
  var running = [sibling]
  if scenario != "missing" { running.append(result) }
  if scenario == "duplicate" { running.append(.init(
    pid: 13,
    launched: date,
    identifier: id,
    wrapper: wrapper,
    executable: executable,
  )) }
  if scenario == "reusedPID" { running[1] = .init(
    pid: 11,
    launched: date.addingTimeInterval(1),
    identifier: id,
    wrapper: wrapper,
    executable: executable,
  ) }
  #expect(verified.matches(result, running: running) == (scenario == "valid"))
}

private func webIdentity(
  _ scenario: String, uuid: String, wrapper: URL, other: URL, template: URL,
) -> GuardedApplicationLaunch? {
  typealias App = GuardedApplicationLaunch
  let host = "com.apple.Safari.WebApp"
  let id = "\(host).\(uuid)"
  let executable = template.appendingPathComponent("Contents/MacOS/Host")
  return App(identifier: id, savedURL: scenario == "savedPath" ? other : wrapper) { identifier in
    if identifier == host {
      return Array(
        repeating: .init(
          url: template,
          info: ["CFBundleIdentifier": host],
          executable: scenario == "noExecutable" ? nil : executable,
        ),
        count: scenario == "duplicateHost" ? 2 : 1,
      )
    }
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "LSTemplateApplication": scenario == "numericMarker" ? NSNumber(value: 1) : NSNumber(value: true),
      "LSTemplateApplicationParameters": [
        "CFBundleIdentifier": scenario == "wrongHost" ? "other" : host,
        "TemplateAppUUID": scenario == "wrongUUID" ? UUID().uuidString : uuid,
      ],
    ]
    return Array(
      repeating: .init(url: wrapper, info: info, executable: nil),
      count: scenario == "duplicateWrapper" ? 2 : 1,
    )
  }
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
  "unregistered",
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
    "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid],
  ]
  let route = webRoute(scenario, id: id, other: other)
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
      return webProcesses(change, pinned: pinned, other: other)
    })
  }
  let menu = current(afterMenu: false)
  #expect(menu == !["outside", "excluded", "global"].contains(scenario))
  #expect((menu && current(afterMenu: true)) == (scenario == "stable"))
}

private func webRoute(_ scenario: String, id: String, other: String) -> ConfigurationFile.ImportedKeyboardRoute {
  ConfigurationFile.ImportedKeyboardRoute(
    keys: [],
    bundleIdentifier: scenario == "global" ? nil : other,
    additionalBundleIdentifiers: ["outside", "global"]
      .contains(scenario) ? nil : [id],
    excludedBundleIdentifiers: scenario == "excluded" ? [id] : nil,
  )
}

private func webProcesses(
  _ change: String, pinned: GuardedApplicationLaunch.Process, other: String,
) -> [GuardedApplicationLaunch.Process]? {
  switch change {
  case "incomplete": nil
  case "duplicate": [pinned, pinned]
  case "restarted": [.init(
      pid: 11,
      launched: pinned.launched.addingTimeInterval(1),
      identifier: pinned.identifier,
      wrapper: pinned.wrapper,
      executable: pinned.executable,
    )]
  case "otherWrapper": [.init(
      pid: 11,
      launched: pinned.launched,
      identifier: other,
      wrapper: pinned.wrapper,
      executable: pinned.executable,
    )]
  default: [pinned]
  }
}

private let invalidRegistrations = [
  "wrongUUID",
  "wrongHost",
  "numericMarker",
  "duplicateWrapper",
  "duplicateHost",
  "noExecutable",
  "savedPath",
]
