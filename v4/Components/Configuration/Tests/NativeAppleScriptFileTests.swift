import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @MainActor
  @Test func `compiled file keyboard claims reject mixed archive and pin evidence`() async throws {
    let fixture = try Fixture()
    let script = Command.Script(
      kind: .appleScript(variant: .regular), source: .path("~/e\u{301}.scpt"), meta: .init(id: "first", name: "File"),
    )
    let data = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: data, encoding: .utf8))
    let trigger = #"{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["^","~","@"]}]}}"#
    let (_, preview) = try await fixture.previewLegacy(
      payload, trigger: trigger, scope: #""rule":{"allowedBundleIdentifiers":["org.example.Source"]},"#,
    )
    var file = try #require(preview.document.file)
    try file.editWorkflow(at: Fixture.address) { $0.execution = "concurrent" }
    file.requiresActivationReview = false
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func candidate(_ copy: ConfigurationFile) -> Bool {
      let routes = copy.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
      return routes[Fixture.address.workflowID] != nil
    }
    try #require(candidate(file))
    var stale = file
    try stale.editWorkflow(at: Fixture.address) { $0.commands[0].keyboardScriptDigest = Data([0]) }
    #expect(!candidate(stale))
    #expect(try stale.workflow(at: Fixture.address).commands[0].editableAppleScriptPath != nil)
    var archived = file
    try archived.editWorkflow(at: Fixture.address) {
      $0.commands[0].legacyPayload = .init(payload)
      $0.commands[0].keyboardScriptDigest = nil
    }
    try #require(candidate(archived))
    try archived.editWorkflow(at: Fixture.address) { $0.commands[0].keyboardScriptDigest = Data([0]) }
    #expect(!candidate(archived))
    #expect(try archived.workflow(at: Fixture.address).commands[0].reviewedAppleScriptFile == nil)
    try file.setAppleScriptFile(at: Fixture.address, commandID: "first", path: "~/é.scpt")
    file = try #require(ConfigurationReader.parse(file.encoded()).file)
    try file.setAppleScriptFile(at: Fixture.address, commandID: "first", path: "~/e\u{301}.scpt")
    file.requiresActivationReview = false
    #expect(!candidate(file))
    #expect(try file.workflow(at: Fixture.address).commands[0].keyboardScriptDigest == nil)
  }

  @Test(arguments: [true, false])
  func `composed compiled imports preserve disabled steps without inheriting keyboard consent`(
    enabled: Bool,
  ) async throws {
    let fixture = try Fixture()
    let resolved = try #require(realpath(fixture.home.path, nil))
    defer { free(resolved) }
    let url = URL(filePath: String(cString: resolved)).appending(path: "fixture.scpt")
    let bytes = Data("FasdUAS inert".utf8)
    try bytes.write(to: url)
    var script = Command.Script(
      kind: .appleScript(variant: .regular), source: .path(url.path), meta: .init(id: "file", name: "Fixture"),
    )
    script.meta.isEnabled = enabled
    let data = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: data, encoding: .utf8))
    let (_, preview) = try await fixture.previewLegacy(Fixture.legacyPayload + "," + payload)
    let file = try #require(preview.document.file)
    let workflow = try file.workflow(at: Fixture.address)
    try #require(workflow.commands.map(\.id) == ["first", "file"])
    let row = workflow.commands[1]
    #expect(row.isEffectivelyEnabled == enabled)
    #expect(row.legacyPayload == nil && row.keyboardScriptDigest == nil)
    #expect(row.editableAppleScriptPath == url.path)
    #expect(workflow.executionSupport.literalInlineShellCommandIDsRequiringApproval == (
      enabled ? ["first", "file"] : ["first"]
    ))
    #expect(InlineShellApproval.reviewedSource(row, single: false, keyboard: true) == nil)
    try preview.document.source.write(to: fixture.location.url)
    let review = try #require(fixture.review(preview.document, "file"))
    #expect(review.compiledAppleScript?.bytes == bytes)
    #expect(!InlineShellApproval.isApproved(review, at: fixture.location))
    try InlineShellApproval.approve(review, at: fixture.location)
    #expect(InlineShellApproval.isApproved(review, at: fixture.location))
    try Data("FasdUAS changed".utf8).write(to: url)
    #expect(!InlineShellApproval.isApproved(review, at: fixture.location))
  }

  @MainActor
  @Test func `compiled upgrade requires fresh approval even at the same location`() async throws {
    let fixture = try Fixture()
    let resolved = try #require(realpath(fixture.home.path, nil))
    defer { free(resolved) }
    let url = URL(filePath: String(cString: resolved)).appending(path: "fixture.scpt")
    try Data("FasdUAS inert".utf8).write(to: url)
    let script = Command.Script(
      kind: .appleScript(variant: .regular), source: .path(url.path), meta: .init(id: "first", name: "Fixture"),
    )
    let data = try JSONEncoder().encode(["scriptCommand": script])
    let payload = try #require(String(data: data, encoding: .utf8))
    let (_, preview) = try await fixture.previewLegacy(payload)
    var file = try #require(preview.document.file)
    let imported = try file.workflow(at: Fixture.address).commands[0]
    #expect(imported.legacyPayload == nil && imported.editableAppleScriptPath == url.path)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: "first", name: "Fixture", isEnabled: true, kind: "scriptCommand",
        content: .unsupported, legacyPayload: .init(payload),
      )
    }
    file.requiresActivationReview = false
    let bytes = try file.encoded()
    try bytes.write(to: fixture.location.url)
    let legacy = try #require(fixture.review(ConfigurationReader.parse(bytes)))
    try InlineShellApproval.approve(legacy, at: fixture.location)
    let layout = try await KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(bytes, layout: layout)
    let pending = try ConfigurationReader.parse(upgraded)
    let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try document.source.write(to: fixture.location.url)
    let native = try #require(fixture.review(document))
    #expect(native.compiledAppleScript?.bytes == legacy.compiledAppleScript?.bytes)
    #expect(!InlineShellApproval.isApproved(native, at: fixture.location))
    try FileManager.default.removeItem(at: url)
    #expect(throws: InlineShellApproval.Failure.self) {
      try InlineShellApproval.approve(native, at: fixture.location)
    }
  }

  @Test func `compiled paths edit only the selected step without opening files`() async throws {
    let fixture = try Fixture()
    let (_, preview) = try await fixture.previewLegacy("")
    var file = try #require(preview.document.file)
    let address = Fixture.address
    for invalid in ["local.scpt", "/tmp/file.applescript", "~/bad\0.scpt"] {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
        try file.setAppleScriptFile(at: address, commandID: nil, path: invalid)
      }
    }
    try file.setAppleScriptFile(at: address, commandID: nil, path: "~/é.scpt")
    let row = try file.workflow(at: address).commands[0]
    #expect(row.editableInlineAppleScript == nil && row.keyboardScriptDigest == nil)
    try file.setAppleScriptFile(at: address, commandID: nil, path: "~/second.scpt")
    let second = try file.workflow(at: address).commands[1]
    let path = "~/e\u{301}.scpt"
    try file.setAppleScriptFile(at: address, commandID: second.id, path: path)
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let workflow = try saved.workflow(at: address)
    let edited = workflow.commands[1]
    #expect(workflow.commands[0].editableAppleScriptPath == "~/é.scpt")
    #expect(workflow.executionSupport.literalInlineShellCommandIDsRequiringApproval == [row.id, second.id])
    #expect(!workflow.executionSupport.supportsKeyboardActivation && !workflow.hasOnlyRepeatableCommands)
    #expect(edited.editableAppleScriptPath?.utf8.elementsEqual(path.utf8) == true)
    #expect(edited.id == second.id && edited.keyboardScriptDigest == nil && saved.requiresActivationReview)
  }
}
