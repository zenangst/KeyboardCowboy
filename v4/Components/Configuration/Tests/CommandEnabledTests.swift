import Commands
@testable import Configuration
import Foundation
import Testing

struct CommandEnabledTests {
  private typealias Row = ConfigurationDocument.CommandRow
  private typealias Writer = ConfigurationWriter
  private struct ToggleExpectation {
    let metadata: Command.Metadata
    let payload: LegacyJSON
    let hasActivation: Bool
  }

  private static let address = Writer.WorkflowAddress(
    configurationID: "config",
    groupID: "group",
    workflowID: "workflow",
  )

  @Test(arguments: [false, true])
  func `toggle changes only the selected command and reviews assigned activation`(hasActivation: Bool) async throws {
    let metadata = Command.Metadata(
      delay: 20, id: "target", name: "Typed name", isEnabled: false, notification: .capsule, variableName: "result",
    )
    let payload = LegacyJSON(#"{"textCommand":{"meta":{"enabled":false},"future":[123456789012345678901234567890]}}"#)
    let target = Row(
      id: "target", name: "Row name", isEnabled: nil, kind: "textCommand",
      content: Self.text("chosen", metadata: metadata), legacyPayload: payload,
    )
    var metadataDisabledMeta = metadata
    metadataDisabledMeta.id = "metadata-disabled"
    let metadataDisabled = Row(
      id: "metadata-disabled", name: "Metadata disabled", isEnabled: true, kind: nil,
      content: Self.text("metadata disabled", metadata: metadataDisabledMeta),
    )
    let rowDisabled = Row(
      id: "row-disabled", name: "Row disabled", isEnabled: false, kind: "future", content: .unsupported,
      legacyPayload: payload,
    )
    let original = try Self.snapshot([metadataDisabled, target, rowDisabled], hasActivation: hasActivation)
    let noOp = try await Self.toggle(false, id: target.id, in: original)
    #expect(noOp.document.source == original.source)

    let enabled = try await Self.toggle(true, id: target.id, in: original)
    let file = try #require(enabled.document.file)
    let workflow = try file.workflow(at: Self.address)
    #expect(file.requiresActivationReview == hasActivation)
    #expect(workflow.commands.map(\.id) == [metadataDisabled.id, target.id, rowDisabled.id])
    #expect(workflow.commands.map(\.isEffectivelyEnabled) == [false, true, false])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(workflow.commands[0]) == encoder.encode(metadataDisabled))
    #expect(try encoder.encode(workflow.commands[2]) == encoder.encode(rowDisabled))

    try await Self.verifyToggleRoundTrip(
      enabled: enabled,
      target: target,
      expectation: .init(metadata: metadata, payload: payload, hasActivation: hasActivation),
      encoder: encoder,
    )
  }

  private static func verifyToggleRoundTrip(
    enabled: Writer.Edit,
    target: Row,
    expectation: ToggleExpectation,
    encoder: JSONEncoder,
  ) async throws {
    let file = try #require(enabled.document.file)
    let workflow = try file.workflow(at: address)
    let updated = workflow.commands[1]
    #expect(updated.id == target.id && updated.name == target.name && updated.kind == target.kind)
    #expect(updated.isEnabled == true && updated.legacyPayload?.source == expectation.payload.source)
    guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
          case let .text(insertion) = steps[0]
    else {
      Issue.record("Expected only the selected insertion to run")
      return
    }

    var expectedMetadata = expectation.metadata
    expectedMetadata.isEnabled = true
    #expect(insertion.meta == expectedMetadata && insertion.input == "chosen")
    #expect(insertion.mode == .typing && insertion.actions == [.insertEnter])
    let approved = try await Writer.prepareActivationApproval(in: enabled.document)
    let disabled = try await Self.toggle(false, id: target.id, in: approved.document)
    let disabledFile = try #require(disabled.document.file)
    let disabledWorkflow = try disabledFile.workflow(at: address)
    #expect(disabledFile.requiresActivationReview == expectation.hasActivation)
    #expect(disabledWorkflow.commands.map(\.isEffectivelyEnabled) == [false, false, false])
    #expect(disabledWorkflow.commands[1].isEnabled == false)
    #expect(try encoder.encode(disabledWorkflow.commands[1].content) == encoder.encode(updated.content))
    #expect(disabledWorkflow.commands[1].legacyPayload?.source == expectation.payload.source)
    guard case let .steps(disabledSteps) = disabledWorkflow.executionSupport else {
      Issue.record("Expected disabled commands to be skipped")
      return
    }

    #expect(disabledSteps.isEmpty)
  }

  @Test func `opaque command data survives toggling and stale edits conflict`() async throws {
    let payload = LegacyJSON(#"{"future":{"opaque":123456789012345678901234567890}}"#)
    let row = Row(
      id: "opaque",
      name: "Opaque",
      isEnabled: nil,
      kind: "future",
      content: .unsupported,
      legacyPayload: payload,
    )
    let original = try Self.snapshot([row])
    let disabled = try await Self.toggle(false, id: row.id, in: original)
    let enabled = try await Self.toggle(true, id: row.id, in: disabled.document)
    for (edit, flag) in [(disabled, false), (enabled, true)] {
      let file = try #require(edit.document.file)
      let workflow = try file.workflow(at: Self.address)
      let saved = try #require(workflow.commands.first)
      #expect(saved.id == row.id && saved.name == row.name && saved.kind == row.kind && saved.isEnabled == flag)
      #expect(saved.legacyPayload?.source == payload.source)
      guard case .unsupported = saved.content else {
        Issue.record("Expected opaque command content")
        return
      }
    }

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    try original.source.write(to: location.url)
    try Writer.save(disabled, at: location)
    try Writer.save(enabled, at: location)
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(disabled, at: location) }
    #expect(try ConfigurationReader.load(from: location.url).source == enabled.document.source)
  }

  @Test func `enabling the only runnable step restores its route pending review`() async throws {
    let row = Row(
      id: "focus", name: "Next Window", isEnabled: false, kind: nil,
      content: .windowFocus(.init(kind: .moveFocusToNextWindowGlobal, meta: .init(id: "focus"))),
    )
    let original = try Self.snapshot([row], hasActivation: true)
    #expect(original.file?.keyboardActivations().isEmpty == true)
    let enabled = try await Self.toggle(true, id: row.id, in: original)
    let file = try #require(enabled.document.file)
    #expect(file.requiresActivationReview)
    #expect(file.activationReview().keyboardActivations.map(\.workflowID) == [Self.address.workflowID])
  }

  @Test func `toggle rejects ambiguous or missing command IDs`() async throws {
    let empty = Row(id: "", name: "Empty ID", isEnabled: false, kind: nil, content: .unsupported)
    let duplicate = Row(id: "duplicate", name: "Duplicate ID", isEnabled: false, kind: nil, content: .unsupported)
    let original = try Self.snapshot([empty, duplicate, duplicate])
    for id in ["", "duplicate", "missing"] {
      await #expect(throws: Writer.SaveError.commandNotFound) {
        try await Self.toggle(true, id: id, in: original)
      }
    }
  }

  private static func text(_ text: String, metadata: Command.Metadata) -> Row.Content {
    .text(.init(kind: .insertText(.init(input: text, mode: .typing, actions: [.insertEnter], meta: metadata))))
  }

  private static func toggle(
    _ enabled: Bool, id: String, in document: ConfigurationDocument,
  ) async throws -> Writer.Edit {
    try await Writer.prepareEdit(in: document) { try $0.setCommandEnabled(enabled, commandID: id, at: address) }
  }

  private static func snapshot(_ commands: [Row], hasActivation: Bool = false) throws -> ConfigurationDocument {
    let workflow = ConfigurationDocument.Workflow(
      id: address.workflowID, name: "Workflow", isEnabled: true, commands: commands,
      keyboardActivation: hasActivation ? .init(keyCode: 12, modifiers: [.control]) : nil,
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
