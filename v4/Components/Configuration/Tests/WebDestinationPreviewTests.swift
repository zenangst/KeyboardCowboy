@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test func `web preview requires a literal HTTPS origin and a bounded manifest scope`() {
  let app = GuardedApplicationLaunch.Registration(url: URL(filePath: "/Fixture.app"), info: [
    "Manifest": ["start_url": "https://example.invalid/inbox/start", "scope": "/inbox/"],
  ], executable: nil)
  #expect(app.coversHTTPS("https://example.invalid/inbox/items?q=1"))
  for value in [
    "http://example.invalid/inbox/",
    "https://example.invalid.other/inbox/",
    "https://www.example.invalid/inbox/",
    "https://example.invalid:8080/inbox/",
    "https://user@example.invalid/inbox/",
    "https://example.invalid/inbox2/",
    "https://example.invalid/inbox/../other",
    "https://example.invalid/inbox/%2E%2e/other",
  ] {
    #expect(!app.coversHTTPS(value))
  }
}

@Test func `replacement preview reports scoped claims without editing the archive or reviewing activation`(
) async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let wrapper = root.appendingPathComponent("Fixture.app", isDirectory: true)
  try FileManager.default.createDirectory(at: wrapper.appending(path: "Contents"), withIntermediateDirectories: true)
  let uuid = UUID().uuidString
  let host = "com.apple.Safari.WebApp"
  let id = "\(host).\(uuid)"
  let info: [String: Any] = [
    "CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "LSTemplateApplication": true,
    "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid],
    "Manifest": ["start_url": "https://example.invalid/"],
  ]
  try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    .write(to: wrapper.appending(path: "Contents/Info.plist"))
  let fixture = WebFixture(root: root, wrapper: wrapper, host: host, id: id, info: info)
  let target = try await KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let result = try await fixture.checkConflicts(target)
  try await fixture.checkFamily(target, result: result)
}

private struct WebFixture {
  typealias Layout = KeyCodeSystem.Layout.LegacyShortcutLookup
  let root: URL
  let wrapper: URL
  let host: String
  let id: String
  let info: [String: Any]
  var url: URL { root.appending(path: "fixture.json") }
  let saved = "com.kagi.kagimacOS.WebApp.fixture"
  func row(_ name: String, _ key: String) -> String {
    """
    {"id":"\(name)","name":"\(name)","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a"},\
    {"key":"\(key)"}]}},
     "commands":[{"openCommand":{"application":{"bundleIdentifier":"\(saved)","bundleName":"Test","displayName":"Test",\
    "path":"\(root.path)/Missing.app"},
     "path":"https://example.invalid/inbox","meta":{"id":"\(name)-command","name":"Open","enabled":true}}}]}
    """
  }

  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "source")
  func registrations(_ scenario: String) -> (String) -> [GuardedApplicationLaunch.Registration] {
    { identifier in
      if identifier == host {
        let app = URL(filePath: "/System/Applications/Host.app", directoryHint: .isDirectory)
        return scenario == "missingHost" ? [] : [.init(
          url: app,
          info: ["CFBundleIdentifier": host],
          executable: app.appending(path: "Contents/MacOS/Host"),
        )]
      }
      let candidate = scenario == "moved" ? root.appending(path: "Other.app") : wrapper
      return Array(
        repeating: .init(url: candidate, info: info, executable: nil),
        count: scenario == "duplicate" ? 2 : 1,
      )
    }
  }

  func preview(
    _ target: Layout, _ scenario: String, in profile: ConfigurationFile,
  ) throws -> ConfigurationFile.WebDestinationPreview {
    try profile.previewWebDestination(
      at: address,
      wrapper: wrapper,
      layout: target,
      registrations: registrations(scenario),
    )
  }

  func stage(
    _ target: Layout,
    _ profile: ConfigurationFile,
    handler: String? = nil,
    scenario: String = "valid",
  ) throws -> ConfigurationFile {
    try profile.stagingWebShortcutCopy(
      at: address,
      wrapper: wrapper,
      expectedHandler: handler ?? id,
      layout: target,
      registrations: registrations(scenario),
    )
  }

  func checkConflicts(_ target: Layout) async throws -> ConfigurationFile.WebDestinationPreview {
    let json = """
    [{"id":"c","name":"Config","groups":[
      {"id":"g","name":"Old","rule":{"allowedBundleIdentifiers":["\(saved)"]},"workflows":[\(row("source", "b"))]},
      {"id":"new","name":"New","rule":{"allowedBundleIdentifiers":["\(id)"]},"workflows":[\(row("exact", "b")),\
    \(row("prefix", "c")),
      {"id":"incoming","name":"incoming","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"d"},\
    {"key":"a"}]}}},
      {"id":"app","name":"app","commands":[],"trigger":{"application":{"bundleIdentifier":"example.other"}}}]},
      {"id":"other","name":"Other","rule":{"allowedBundleIdentifiers":["example.other"]},\
    "workflows":[\(row("ignored", "b"))]}
    ]}]
    """
    try Data(json.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let file = try #require(draft.document.file)
    let before = try file.encoded()
    let result = try preview(target, "valid", in: file)
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage(target, file) }
    #expect(result.jointReview == nil)
    #expect(result.matchesManifest && result.candidate == id && result.savedHandler == saved)
    #expect(result.exactClaims == ["New › exact"] && result.prefixClaims == ["New › prefix"])
    #expect(result.sameURLClaims.isEmpty && result.incomingClaims == ["New › incoming"] && result.unresolved == 0)
    for scenario in ["duplicate", "missingHost", "moved"] {
      #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) { try preview(target, scenario, in: file) }
    }
    #expect(try file.encoded() == before)
    return result
  }

  private func familyJSON() -> String {
    let leaders = "cdefghijklmnop".map { key in
      """
      {"id":"leaf-\(key)","name":"Leaf","trigger":{"keyboardShortcuts":{"allowRepeat":false,"leaderKey":true,\
      "shortcuts":[{"key":"a"},{"key":"\(key)"}]}},
       "commands":[{"openCommand":{"path":"https://example.invalid/\(key)","meta":{"id":"url-\(key)","name":"Open",\
      "enabled":true}}}]}
      """
    }
    .joined(separator: ",")
    let source = row("source", "b").replacingOccurrences(
      of: "\"shortcuts\":",
      with: "\"holdDuration\":0.08,\"allowRepeat\":false,\"shortcuts\":",
    )
    return """
    [{"id":"c","name":"Config","groups":[
      {"id":"owner","name":"Owner","workflows":[{"id":"folder","name":"Folder",\
    "commands":[{"openCommand":{"path":"\(root.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"a"},{"key":"r"}]}}},
      {"id":"second","name":"Other Folder","commands":[{"openCommand":{"path":"\(root.path)",\
    "meta":{"id":"other-folder",\
    "name":"Folder","enabled":true}}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"a"},{"key":"s"}]}}}]},
      {"id":"local","name":"Local","rule":{"allowedBundleIdentifiers":["\(id)"]},"workflows":[
      {"id":"local-menu","name":"Menu","commands":[{"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},\
    "tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Choose"}}]}}],
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"e"}]}}}]},
      {"id":"new","name":"New","rule":{"allowedBundleIdentifiers":["\(id)"]},"workflows":[\(leaders)]},
      {"id":"g","name":"Old","rule":{"allowedBundleIdentifiers":["\(saved)"]},"workflows":[\(source),\
    \(row("sibling", "z"))]}
    ]}]
    """
  }

  func checkFamily(_ target: Layout, result: ConfigurationFile.WebDestinationPreview) async throws {
    let family = familyJSON()
    try Data(family.utf8).write(to: url)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var profile = try #require(imported.document.file)
    let unavailable = try #require(preview(target, "valid", in: profile).jointReview)
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage(target, profile) }
    #expect(!unavailable.preservesRoutes && unavailable.atRisk == 0)
    try profile.importOriginalKeyboardTriggers(in: "local", layout: target)
    try profile.importOriginalKeyboardTriggers(in: "owner", layout: target)
    try profile.importOriginalKeyboardTriggers(in: "local", layout: target)
    try profile.importOriginalKeyboardTriggers(in: "new", layout: target)
    let snapshot = try profile.encoded()
    let joint = try #require(preview(target, "valid", in: profile).jointReview)
    #expect(joint.atRisk == 14)
    #expect(joint.preservesRoutes)
    #expect(profile.legacyKeyboardRoutes(layout: target, requireMarker: true)
      .values
      .filter { $0.leaderKey == true }
      .count == 14)
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage(
      target,
      profile,
      handler: "changed",
    ) }
    #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) { try stage(
      target,
      profile,
      scenario: "duplicate",
    ) }
    let staged = try stage(target, profile)
    #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: target).isEmpty)
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage(target, staged) }
    let original = try profile.workflow(at: address)
    let copy = try #require(staged.configurations[0].groups.last?.workflows.first)
    #expect(copy.id != original.id && copy.commands[0].id != original.commands[0].id)
    #expect(copy.trigger?.source == original.trigger?.source && copy.originalOpenDestination?.path == result
      .destination)
    #expect(copy.originalOpenDestination?.application?.bundleIdentifier == id)
    let activated = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
      .document
    var routes = try #require(activated.file).approvedImportedKeyboardRoutes(layout: target)
    #expect(routes.removeValue(forKey: copy.id)?.allowedBundles == [id])
    #expect(routes == profile.legacyKeyboardRoutes(layout: target, requireMarker: true))
    var restored = staged
    restored.configurations[0].groups.removeLast()
    #expect(try restored.encoded() == snapshot)
    #expect(try profile.encoded() == snapshot)
  }
}
