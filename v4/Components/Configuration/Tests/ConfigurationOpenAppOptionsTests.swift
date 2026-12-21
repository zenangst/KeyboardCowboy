import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationOpenAppOptionsTests {
  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "workflow",
  )
  private static let application = ApplicationCatalog.Application(
    bundleIdentifier: "com.example.App", bundleName: "Example", displayName: "Saved Display Name", path: "/Example.app",
  )
  private static let legacy = #"""
  {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.example.App","bundleName":"Example",\#
  "displayName":"Saved Display Name","path":"/Example.app"},"meta":{"id":"app","enabled":false,"name":"Saved Name",\#
  "notification":"capsule","delay":0.5,"variableName":"result"},"modifiers":["background","hidden",\#
  "waitForAppToLaunch"]}}
  """#
  private static let opaque = #"{"future":[123456789012345678901234567890,1]}"#

  @Test(arguments: [
    Set<Command.Application.Modifier>(), [.background, .hidden, .waitForAppToLaunch], [.onlyIfNotRunning],
    [.switchSpace, .waitForAppToLaunch],
  ])
  func `Open App option edits replace the flags without changing metadata`(
    modifiers: Set<Command.Application.Modifier>,
  ) async throws {
    let command = try JSONDecoder().decode([String: Command.Application].self, from: Data(Self.legacy.utf8))
    let previous = try #require(command["applicationCommand"])
    let original = try Self.snapshot(previous, legacy: Self.legacy)
    let row = try #require(original.file).workflow(at: Self.address).commands[1]
    var sameTarget = Self.application
    sameTarget.displayName = "Current Display Name"
    let edit = try await Self.edit(original, application: sameTarget, modifiers: modifiers)
    let file = try #require(edit.document.file)
    let rows = try file.workflow(at: Self.address).commands
    let updated = rows[1]
    let result = try #require(updated.editableOpenAppCommand)
    #expect(rows.map(\.id) == ["opaque", "app"])
    #expect(rows[0].legacyPayload?.source == Self.opaque)
    #expect(updated.legacyPayload?.source == Self.legacy)
    #expect(updated.name == row.name && updated.isEnabled == row.isEnabled && updated.kind == row.kind)
    #expect(result.action == .open && result.meta == previous.meta)
    #expect(result.application == previous.application && result.application.displayName == previous.application
      .displayName)
    #expect(result.modifiers == modifiers)
    #expect(!file.requiresActivationReview)
    #expect((edit.document.source == original.source) == (modifiers == previous.modifiers))
  }

  @Test func `Open App option edits validate Switch Space combinations`() async throws {
    let command = Command.Application(
      id: "app",
      application: Self.application,
      modifiers: [.switchSpace, .waitForAppToLaunch],
    )
    let original = try Self.snapshot(command)
    for invalid: Set<Command.Application.Modifier> in [[.background, .switchSpace], [.hidden, .switchSpace]] {
      await #expect(throws: ConfigurationWriter.SaveError.invalidOpenAppModifiers) {
        try await Self.edit(original, modifiers: invalid)
      }
    }
    let replacement = ApplicationCatalog.Application(
      bundleIdentifier: "com.example.New", bundleName: "New", path: "/New.app",
    )
    let edit = try await Self.edit(original, application: replacement, modifiers: [.background, .onlyIfNotRunning])
    let result = try #require(try edit.document.file?.workflow(at: Self.address).commands[1].editableOpenAppCommand)
    #expect(result.application == replacement)
    #expect(result.modifiers == [.background, .onlyIfNotRunning])
  }

  @Test func `upgrading imported Open App options preserves remaining options and is idempotent`() async throws {
    let legacy = Self.legacy.replacingOccurrences(of: #""hidden""#, with: #""hidden","addToStage""#)
    let command = try JSONDecoder().decode([String: Command.Application].self, from: Data(legacy.utf8))
    let original = try Self.snapshot(#require(command["applicationCommand"]), legacy: legacy)
    let noOp = try await ConfigurationWriter.prepareEdit(in: original) { _ in }
    #expect(noOp.document.source != original.source)
    let saved = try #require(noOp.document.file?.workflow(at: Self.address).commands[1].editableOpenAppCommand)
    #expect(saved == command["applicationCommand"])
    #expect(try !#require(String(data: noOp.document.source, encoding: .utf8)?.contains("addToStage")))
    let second = try await ConfigurationWriter.prepareEdit(in: noOp.document) { _ in }
    #expect(second.document.source == noOp.document.source)
    let edited = try await Self.edit(noOp.document, modifiers: [.onlyIfNotRunning])
    #expect(try edited.document
      .file?
      .workflow(at: Self.address)
      .commands[1]
      .editableOpenAppCommand?
      .modifiers == [.onlyIfNotRunning])
  }

  @Test func `a native application with old options saves canonically and reviews assigned triggers`() async throws {
    let command = Command.Application(application: Self.application, modifiers: [.background, .hidden])
    let snapshot = try Self.snapshot(command)
    var file = try #require(snapshot.file)
    try file.editWorkflow(at: Self.address) { $0.keyboardActivation = .init(keyCode: 6, modifiers: [.control]) }
    let json = try #require(try String(data: file.encoded(), encoding: .utf8)?
      .replacingOccurrences(of: #""background""#, with: #""hidden","addToStage","background""#))
    let old = try ConfigurationReader.parse(Data(json.utf8))
    let updated = try await ConfigurationWriter.prepareEdit(in: old) { _ in }.document
    #expect(updated.file?.requiresActivationReview == true)
    #expect(try updated.file?.workflow(at: Self.address).commands[1].editableOpenAppCommand == command)
    #expect(try !#require(String(data: updated.source, encoding: .utf8)?.contains("addToStage")))
    let again = try await ConfigurationWriter.prepareEdit(in: updated) { _ in }.document
    #expect(again.source == updated.source)
  }

  private static func edit(
    _ snapshot: ConfigurationDocument, application: ApplicationCatalog.Application = application,
    modifiers: Set<Command.Application.Modifier>,
  ) async throws -> ConfigurationWriter.Edit {
    try await ConfigurationWriter.prepareEdit(in: snapshot) {
      try $0.setOpenApp(at: address, commandID: "app", application: application, modifiers: modifiers)
    }
  }

  private static func snapshot(_ command: Command.Application, legacy: String? = nil) throws -> ConfigurationDocument {
    let rows: [ConfigurationDocument.CommandRow] = [
      .init(
        id: "opaque",
        name: "Opaque",
        isEnabled: false,
        kind: "future",
        content: .unsupported,
        legacyPayload: LegacyJSON(opaque),
      ),
      .init(
        id: "app",
        name: "App Row",
        isEnabled: nil,
        kind: "applicationCommand",
        content: .application(command),
        legacyPayload: legacy.map(LegacyJSON.init),
      ),
    ]
    let workflow = ConfigurationDocument.Workflow(
      id: address.workflowID,
      name: "Workflow",
      isEnabled: true,
      commands: rows,
    )
    let group = ConfigurationDocument.Group(
      id: address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
    )
    let file = ConfigurationFile(
      configurations: [.init(id: address.configurationID, name: "Config", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }
}
