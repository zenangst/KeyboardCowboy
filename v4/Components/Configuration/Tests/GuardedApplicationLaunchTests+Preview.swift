import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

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
  "missingHost",
])
func `import preview reports only verified alternative destinations without changing the command`(
  _ scenario: String,
) throws {
  typealias Registration = GuardedApplicationLaunch.Registration
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let web = ["webApp", "missingHost"].contains(scenario)
  let id = web ? "\(host).\(uuid)" : "example.fixture"
  let saved = "/Applications/Original.app"
  let url = URL(filePath: scenario == "exact" ? saved : "/Applications/Moved.app", directoryHint: .isDirectory)
  let row = destinationRow(scenario, id: id, saved: saved)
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
        executable: template.appendingPathComponent("Contents/MacOS/Host"),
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
      count: scenario == "missing" ? 0 : scenario == "duplicate" ? 2 : 1,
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

private func destinationRow(_ scenario: String, id: String, saved: String) -> ConfigurationDocument.CommandRow {
  let command = Command.Application(
    action: scenario == "hide" ? .hide : .open,
    application: .init(bundleIdentifier: id, bundleName: "Fixture", path: saved),
  )
  return ConfigurationDocument.CommandRow(
    id: "app",
    name: "Fixture",
    isEnabled: scenario != "disabled",
    kind: nil,
    content: scenario == "openURL" ? .open(.init(
      application: command.application,
      path: "https://example.invalid",
    )) : .application(command),
  )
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
      ofItemAtPath: binary.path,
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
