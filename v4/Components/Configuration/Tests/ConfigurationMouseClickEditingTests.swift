import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationMouseClickEditingTests {
  private typealias Writer = ConfigurationWriter
  private static let address = Writer.WorkflowAddress(
    configurationID: "fixture",
    groupID: "manual",
    workflowID: "saved-mouse",
  )

  @Test(arguments: [
    Command.Mouse.Anchor.topLeading, .top, .topTrailing,
    .leading, .center, .trailing,
    .bottomLeading, .bottom, .bottomTrailing,
  ])
  func `relative anchors round trip as saved click steps`(_ anchor: Command.Mouse.Anchor) async throws {
    let source = try await Writer.prepareActivationApproval(in: imported()).document
    let added = try await Writer.prepareEdit(in: source) {
      try $0.setMouseClick(at: Self.address, commandID: nil, kind: .click(.focused(anchor)))
    }.document
    let file = try #require(added.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.last)
    let command = try #require(row.editableMouseClick)
    #expect(!file.requiresActivationReview)
    #expect(command.kind == .click(.focused(anchor)))
    #expect(!row.id.isEmpty && command.meta.id == row.id)
    #expect(row.name == "Mouse Click" && row.isEnabled == true)
    guard case let .steps(steps) = file.executionSupport(for: workflow),
          case let .mouseClick(step) = steps.last
    else {
      Issue.record("Expected the new command to run as a saved mouse click")
      return
    }

    #expect(step.kind == command.kind)
  }

  @Test(arguments: [
    Command.Mouse.Kind.doubleClick(.focused(.center)),
    .rightClick(.focused(.center)),
    .click(.focused(.custom(x: 50, y: 50))),
  ])
  func `unsupported actions and absolute coordinates cannot be authored`(_ kind: Command.Mouse.Kind) async throws {
    let source = try await imported()
    for id in [nil, "mouse"] {
      await #expect(throws: Writer.SaveError.unsupportedMouseClick) {
        try await Writer.prepareEdit(in: source) {
          try $0.setMouseClick(at: Self.address, commandID: id, kind: kind)
        }
      }
    }

    let command = Command.Mouse(kind: kind, meta: .init(id: "unsupported", name: "Unsupported Click"))
    let unsupported = try await Writer.prepareEdit(in: source) { file in
      try file.editWorkflow(at: Self.address) {
        $0.commands.append(.init(
          id: command.meta.id,
          name: command.meta.name,
          isEnabled: true,
          kind: "mouseCommand",
          content: .mouse(command),
        ))
      }
    }.document
    let file = try #require(unsupported.file)
    #expect(try file.workflow(at: Self.address).commands.last?.editableMouseClick == nil)
    await #expect(throws: Writer.SaveError.unsupportedMouseClick) {
      try await Writer.prepareEdit(in: unsupported) {
        try $0.setMouseClick(at: Self.address, commandID: command.meta.id, kind: .click(.focused(.center)))
      }
    }
  }

  @Test func `legacy edit preserves provenance and metadata and requests review for assigned workflows`() async throws {
    let source = try await imported()
    let approved = try await Writer.prepareEdit(in: source) { file in
      try file.editWorkflow(at: Self.address) {
        $0.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
        $0.applicationActivationBundleID = "com.example.fixture"
      }
      file.requiresActivationReview = false
    }.document
    let originalFile = try #require(approved.file)
    let original = try #require(originalFile.workflow(at: Self.address).commands.first)
    let originalCommand = try #require(original.editableMouseClick)
    let originalPayload = try #require(original.legacyPayload)

    let unchanged = try await Writer.prepareEdit(in: approved) {
      try $0.setMouseClick(at: Self.address, commandID: original.id, kind: originalCommand.kind)
    }.document
    #expect(unchanged.source == approved.source)

    let edited = try await Writer.prepareEdit(in: approved) {
      try $0.setMouseClick(at: Self.address, commandID: original.id, kind: .click(.focused(.bottomTrailing)))
    }.document
    let file = try #require(edited.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.first)
    #expect(row.id == original.id && row.name == original.name && row.isEnabled == original.isEnabled && row
      .kind == original.kind)
    #expect(row.editableMouseClick?.kind == .click(.focused(.bottomTrailing)))
    #expect(row.editableMouseClick?.meta == originalCommand.meta)
    #expect(row.legacyPayload?.source == originalPayload.source)
    #expect(file.requiresActivationReview)
    #expect(workflow.keyboardActivation?.keyCode == 12)
    #expect(workflow.applicationActivationBundleID == "com.example.fixture")
    let review = file.activationReview()
    #expect(review.runnableWorkflows.contains { $0.id == Self.address.workflowID })
    #expect(review.keyboardActivations.isEmpty)
    #expect(review.applicationActivation == nil)
  }

  @Test func `unmodeled legacy mouse data stays read only`() async throws {
    let source = try await imported()
    let opaque = try await Writer.prepareEdit(in: source) {
      try $0.editWorkflow(at: Self.address) {
        let payload = try #require($0.commands[0].legacyPayload)
        $0.commands[0].legacyPayload = LegacyJSON(payload.source.replacingOccurrences(
          of: #""kind":"#,
          with: #""future":true,"kind":"#,
        ))
      }
    }.document
    let file = try #require(opaque.file)
    let row = try #require(file.workflow(at: Self.address).commands.first)
    #expect(row.legacyPayload?.source.contains(#""future":true"#) == true)
    #expect(row.editableMouseClick == nil)
    await #expect(throws: Writer.SaveError.unsupportedMouseClick) {
      try await Writer.prepareEdit(in: opaque) {
        try $0.setMouseClick(at: Self.address, commandID: row.id, kind: .click(.focused(.topLeading)))
      }
    }
  }

  private func imported() async throws -> ConfigurationDocument {
    let fixture = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .appending(path: "../../../Scripts/Fixtures/LegacyManualActions.json")
      .standardizedFileURL
    return try await Writer.prepareLegacyImport(from: fixture).document
  }
}
