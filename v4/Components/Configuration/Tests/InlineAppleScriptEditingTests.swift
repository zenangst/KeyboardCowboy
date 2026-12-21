import Commands
@testable import Configuration
import Foundation
import Testing

struct InlineAppleScriptEditingTests {
  private typealias Writer = ConfigurationWriter
  private typealias Row = ConfigurationDocument.CommandRow

  private static let address = Writer.WorkflowAddress(
    configurationID: "config",
    groupID: "group",
    workflowID: "workflow",
  )
  private static let source = "  -- inert \"fixture\"\r\n\t-- cafe\u{301}  \n"
  private static let metadata = Command.Metadata(
    delay: 20, id: "script", name: "Custom Script", isEnabled: false, notification: .capsule, variableName: "result",
  )

  @Test func `adding source preserves its bytes and requires review for a manual-only workflow`() async throws {
    let original = try Self.snapshot([])
    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setInlineAppleScript(at: Self.address, commandID: nil, source: Self.source)
    }

    let file = try #require(edit.document.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.first)
    let script = try #require(row.editableInlineAppleScript)
    #expect(script.source.utf8.elementsEqual(Self.source.utf8))
    #expect(row.id == script.command.id && row.isEffectivelyEnabled)
    #expect(file.requiresActivationReview)
    #expect(throws: ConfigurationFile.RunBlocker.pendingReview) {
      try file.workflowForRun(workflow.id)
    }
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [workflow.id])
    #expect(file.activationReview().keyboardActivations.isEmpty)
    #expect(file.executionSupport(for: workflow).editorRunBlocker == .requiresExternalContext)
  }

  @Test func `editing modifies only source and keeps archival payload and metadata`() async throws {
    let script = Command.Script(
      kind: .appleScript(variant: .regular),
      source: .inline(Self.source),
      meta: Self.metadata,
    )
    let encoded = try JSONEncoder().encode(["scriptCommand": script])
    var row = Self.row(script)
    row.legacyPayload = try LegacyJSON(#require(String(data: encoded, encoding: .utf8)))
    let original = try Self.snapshot([row])
    let commandID = row.id
    let noOp = try await Writer.prepareEdit(in: original) {
      try $0.setInlineAppleScript(at: Self.address, commandID: commandID, source: Self.source)
    }
    #expect(noOp.document.source == original.source)

    // Swift String equality ignores normalization differences; script source is opaque.
    let revised = Self.source.precomposedStringWithCanonicalMapping
    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setInlineAppleScript(at: Self.address, commandID: commandID, source: revised)
    }
    let file = try #require(edit.document.file)
    let updated = try #require(file.workflow(at: Self.address).commands.first)
    let edited = try #require(updated.editableInlineAppleScript)
    #expect(edited.source.utf8.elementsEqual(revised.utf8))
    #expect(edited.command.meta == Self.metadata)
    #expect(updated.id == row.id && updated.name == row.name && updated.kind == row.kind && updated.isEnabled == row
      .isEnabled)
    #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
    #expect(file.requiresActivationReview)
  }

  @Test(arguments: ["", " \n\t", "-- inert\0"])
  func `blank or null-containing source is refused`(source: String) async throws {
    let original = try Self.snapshot([])
    await #expect(throws: Writer.SaveError.invalidInlineAppleScriptSource) {
      try await Writer.prepareEdit(in: original) {
        try $0.setInlineAppleScript(at: Self.address, commandID: nil, source: source)
      }
    }
  }

  @Test func `non-inline variants lossy legacy rows and ambiguous rows cannot be edited`() async throws {
    let script = Command.Script(
      kind: .appleScript(variant: .regular),
      source: .inline(Self.source),
      meta: Self.metadata,
    )
    let row = Self.row(script)
    var lossy = row
    lossy.legacyPayload = LegacyJSON(
      #"""
      {"scriptCommand":{"kind":"scpt","source":{"inline":{"_0":"-- archival fixture"}},"meta":{"id":"script",\#
      "name":"Custom Script","enabled":false},"future":true}}
      """#,
    )
    let readOnly = [
      lossy,
      Self.row(.init(kind: .appleScript(variant: .regular), source: .path("inert-fixture.scpt"))),
      Self.row(.init(kind: .appleScript(variant: .jxa), source: .inline(Self.source))),
      Self.row(.init(kind: .shellScript, source: .inline(Self.source))),
    ]
    for candidate in readOnly {
      #expect(candidate.editableInlineAppleScript == nil)
    }
    for rows in readOnly.map({ [$0] }) + [[row, row]] {
      let original = try Self.snapshot(rows)
      await #expect(throws: Writer.SaveError.unsupportedInlineAppleScript) {
        try await Writer.prepareEdit(in: original) {
          try $0.setInlineAppleScript(at: Self.address, commandID: row.id, source: "-- replacement fixture")
        }
      }
    }
  }

  private static func row(_ script: Command.Script) -> Row {
    .init(id: "script", name: "Script Row", isEnabled: nil, kind: "scriptCommand", content: .script(script))
  }

  private static func snapshot(_ commands: [Row]) throws -> ConfigurationDocument {
    let workflow = ConfigurationDocument.Workflow(
      id: address.workflowID, name: "Workflow", isEnabled: true, commands: commands,
      keyboardActivation: .init(keyCode: 12, modifiers: [.control]),
    )
    let group = ConfigurationDocument.Group(
      id: address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
    )
    let file = ConfigurationFile(
      configurations: [.init(id: address.configurationID, name: "Configuration", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }
}
