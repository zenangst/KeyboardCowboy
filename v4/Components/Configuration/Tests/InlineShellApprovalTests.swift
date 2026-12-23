import Commands
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
import Testing

struct InlineShellApprovalTests {
  @MainActor @Test func `reviewing new script eligibility preserves only the prior keyboard grant`() async throws {
    let fixture = try Fixture()
    let legacy = fixture.home.appending(path: "legacy.json")
    let source = #"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"workflow","name":"Prior","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
    "shortcuts":[{"key":"p","modifiers":["fn"]}]}},"commands":[\#(Fixture.legacyPayload)]},
      {"id":"owner","name":"Folder","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},\#
    {"key":"f"},{"key":"a"}]}},
       "commands":[{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}]},
      {"id":"leaf","name":"New","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
    "shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"g"},{"key":"b"}]}},
       "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"printf fixture"}},\#
    "meta":{"id":"second","name":"New","enabled":true}}}]}
    ]}]}]
    """#
    try Data(source.utf8).write(to: legacy)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let document = try ConfigurationWriter.saveImport(draft, at: fixture.location, approveAll: true)
    let grant = try #require(InlineShellApproval.keyboardReview(
      in: document,
      at: fixture.location,
      workflow: Fixture.address,
      commandID: "first",
    ))
    try InlineShellApproval.approve(grant, at: fixture.location)
    let store = InlineShellApproval.keyboardApprovalURL(at: fixture.location)
    let before = try Data(contentsOf: store)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let file = try #require(document.file)
    let preview = try file.previewOriginalKeyboardTrigger(
      at: .init(configurationID: "config", groupID: "group", workflowID: "owner"),
      layout: layout,
    )
    #expect(preview.newShellProposals.map(\.workflowID) == ["leaf"])
    let edit = try await ConfigurationWriter.prepareEdit(in: document) { $0 = preview.file }
    try ConfigurationWriter.save(edit, at: fixture.location)
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: edit.document)
    try ConfigurationWriter.save(approval, at: fixture.location)
    #expect(try Data(contentsOf: store) == before)
    #expect(!FileManager.default.fileExists(atPath: fixture.sidecar.path))
    #expect(Set(InlineShellApproval.approvedKeyboardReviews(in: approval.document, at: fixture.location).keys) ==
      ["workflow"])
  }

  @Test(arguments: [true, false])
  func `review follows the executable path across file edits`(pathSource: Bool) async throws {
    let fixture = try Fixture()
    let helper = fixture.home.appending(path: pathSource ? "fixture helper" : "helper")
    try Data("#!/bin/sh\n# first\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let source = pathSource ? helper.path : "\(helper.path) --example arg"
    let payload = Fixture.legacyPayload.replacingOccurrences(
      of: Fixture.legacySource,
      with: #"{"\#(pathSource ? "path" : "inline")":{"_0":"\#(source)"}}"#,
    )
    let (_, preview) = try await fixture.previewLegacy(payload)
    let document = try ConfigurationWriter.saveImport(preview, at: fixture.location, approveAll: true)
    let initial = try #require(fixture.review(document))
    #expect(initial.executableShellArguments == (pathSource ? [helper.path] : nil))
    #expect(initial.usesLegacyDirectShell == !pathSource)
    try InlineShellApproval.approve(initial, at: fixture.location)
    try Data("#!/bin/bash\n# second\n".utf8).write(to: helper)
    let updated = try #require(fixture.review(document))
    #expect(InlineShellApproval.approvedSource(for: updated, at: fixture.location) == source)
    try FileManager.default.removeItem(at: helper)
    let missing = try #require(fixture.review(document))
    #expect(InlineShellApproval.approvedSource(for: missing, at: fixture.location) == source)
  }

  @Test(arguments: ["capsule", "bezel", "commandPanel"])
  func `retained notification reparse preserves exact source and cannot override the saved enabled bit`(
    option: String,
  ) async throws {
    let fixture = try Fixture()
    let payload = Fixture.legacyPayload.replacingOccurrences(of: #""delay":125"#, with: #""notification":"\#(option)""#)
    let (_, preview) = try await fixture.previewLegacy(payload)
    var file = try #require(preview.document.file)
    let original = try #require(file.workflow(at: Fixture.address).commands.first)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: original.id,
        name: original.name,
        isEnabled: true,
        kind: "scriptCommand",
        content: .unsupported,
        legacyPayload: .init(payload),
      )
    }
    let bytes = try file.encoded()
    let parsed = try ConfigurationReader.parse(bytes)
    let restored = try #require(parsed.file?.workflow(at: Fixture.address).commands.first)
    #expect(parsed.source == bytes)
    #expect(restored.editableLiteralInlineShell?.command == ConfigurationDocument.CommandRow
      .retainedLiteralInlineShell(.init(payload)))
    #expect(restored.editableLiteralInlineShell?.source == original.editableLiteralInlineShell?.source)
    #expect(restored.legacyPayload?.source == payload)
    let revision = try #require(restored.inlineShellRevision)
    #expect(try ConfigurationReader.parse(bytes)
      .file?
      .workflow(at: Fixture.address)
      .commands
      .first?
      .inlineShellRevision == revision)
    #expect(try ConfigurationReader.parse(#require(parsed.upgradedSource)).upgradedSource == nil)
    let review = try #require(fixture.review(parsed))
    #expect(review.source.utf8.elementsEqual(Fixture.source.utf8))
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: original.id,
        name: original.name,
        isEnabled: false,
        kind: "scriptCommand",
        content: .unsupported,
        legacyPayload: .init(payload),
      )
    }
    #expect(try ConfigurationReader.parse(file.encoded()).upgradedSource == nil)
  }

  final class Fixture {
    static let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "group", workflowID: "workflow",
    )
    static let source = "printf 'é'"
    static let legacySource = #"{"inline":{"_0":"printf 'é'"}}"#
    static let legacyPayload = #"""
    {"scriptCommand":{"kind":"sh", "source":\#(legacySource), "meta":{"id":"first","name":"Shell","enabled":true,\#
    "variableName":"result","delay":125}}}
    """#

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location: ConfigurationLocation
    var sidecar: URL { location.url.deletingLastPathComponent().appending(path: "inline-shell-approvals.json") }

    init() throws {
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func previewLegacy(
      _ commands: String = Fixture.legacyPayload,
      trigger: String? = nil,
      scope: String = "",
    ) async throws -> (ConfigurationDocument, ConfigurationWriter.LegacyImport) {
      let legacy = home.appending(path: "legacy.json")
      let binding = trigger.map { #","execution":"serial","trigger":\#($0)"# } ?? ""
      try Data(#"""
      [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group",\#(scope)"workflows":[
        {"id":"workflow","name":"Workflow","commands":[\#(commands)]\#(binding)}
      ]}]}]
      """#.utf8).write(to: legacy)
      return try await (ConfigurationReader.load(from: legacy), ConfigurationWriter.prepareLegacyImport(from: legacy))
    }

    func enroll(_ ids: [String]) async throws -> ConfigurationDocument {
      let rows = ids.map { id in
        ConfigurationDocument.CommandRow(
          id: id, name: "Shell", isEnabled: true, kind: "scriptCommand",
          content: .script(.init(kind: .shellScript, source: .inline(Self.source), meta: .init(id: id))),
        )
      }
      let workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: rows)
      let group = ConfigurationDocument.Group(
        id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
      )
      let file = ConfigurationFile(configurations: [.init(id: "config", name: "Configuration", groups: [group])])
      try file.encoded().write(to: location.url)
      let document = try ConfigurationReader.load(from: location.url)
      #expect(review(document) == nil)
      let edit = try await ConfigurationWriter.prepareEdit(in: document) { file in
        for id in ids {
          try file.setLiteralInlineShellSource(Self.source, commandID: id, at: Self.address)
        }
      }
      try ConfigurationWriter.save(edit, at: location)
      return edit.document
    }

    func edit(_ document: ConfigurationDocument, to source: String) async throws -> ConfigurationDocument {
      let edit = try await ConfigurationWriter.prepareEdit(in: document) {
        try $0.setLiteralInlineShellSource(source, commandID: "first", at: Self.address)
      }
      try ConfigurationWriter.save(edit, at: location)
      return edit.document
    }

    func review(_ document: ConfigurationDocument, _ id: String = "first") -> InlineShellApproval.Review? {
      InlineShellApproval.review(in: document, at: location, workflow: Self.address, commandID: id)
    }
  }
}
