import Commands
@testable import Configuration
import Foundation
import Testing

struct WindowFocusEditingTests {
  typealias Kind = Command.WindowFocus.Kind
  private typealias Writer = ConfigurationWriter
  private static let address = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "focus")

  @Test(arguments: [true, false])
  func `conflicting command IDs survive a rename but block dispatch and targeted edits`(enabled: Bool) async throws {
    let command = Command.WindowFocus(kind: .moveFocusToNextWindowGlobal, meta: .init(id: "metadata", name: "Next"))
    let row = ConfigurationDocument.CommandRow(
      id: "row",
      name: "Next",
      isEnabled: enabled,
      kind: "windowFocusCommand",
      content: .windowFocus(command),
    )
    let source = try snapshot(existing: row, assigned: true)
    let renamed = try await Writer.prepareEdit(in: source) {
      try $0.editWorkflow(at: Self.address) { $0.name = "Renamed" }
    }
    var file = try #require(renamed.document.file)
    let workflow = try file.workflow(at: Self.address)
    #expect(workflow.name == "Renamed")
    #expect(workflow.commands.first?.id == "row")
    #expect(workflow.commands.first?.content.commandMetadata?.id == "metadata")
    #expect(!workflow.executionSupport.isRunnable)
    #expect(file.activationReview().keyboardActivations.isEmpty)
    #expect(file.applicationActivation() == nil)
    #expect(throws: ConfigurationFile.RunBlocker.unsupported) { try file.workflowForRun(workflow.id) }
    #expect(throws: Writer.SaveError.unsupportedWorkflowDuplication) {
      try file.duplicateWorkflow(at: Self.address, withID: "copy")
    }
    #expect(throws: Writer.SaveError.commandNotFound) {
      try file.setWindowFocus(at: Self.address, commandID: row.id, kind: .moveFocusToNextWindowOnLeft)
    }
    let competitor = ConfigurationDocument.Workflow(
      id: "other", name: "Other", isEnabled: true, commands: [focusRow(.moveFocusToNextWindowGlobal)],
      keyboardActivation: workflow.keyboardActivation,
    )
    file.configurations[0].groups[0].workflows.append(competitor)
    #expect(file.keyboardActivations().isEmpty)
    file.configurations[0].groups[0].workflows.removeFirst()
    #expect(file.keyboardActivations().map(\.workflowID) == ["other"])
  }

  @Test(arguments: Kind.allCases.filter(\.isSupportedManually))
  func `supported action can be added and edited`(_ kind: Kind) async throws {
    let source = try snapshot()
    let added = try await Writer.prepareEdit(in: source) {
      try $0.setWindowFocus(at: Self.address, commandID: nil, kind: kind)
    }
    let file = try #require(added.document.file)
    let row = try #require(file.workflow(at: Self.address).commands.last)
    #expect(row.editableWindowFocus?.kind == kind)
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [Self.address.workflowID])
    #expect(!file.requiresActivationReview)

    let replacement: Kind = kind == .moveFocusToNextWindowGlobal ? .moveFocusToPreviousWindowGlobal :
      .moveFocusToNextWindowGlobal
    let edited = try await Writer.prepareEdit(in: added.document) {
      try $0.setWindowFocus(at: Self.address, commandID: row.id, kind: replacement)
    }
    let editedFile = try #require(edited.document.file)
    let updated = try #require(editedFile.workflow(at: Self.address).commands.last)
    #expect(updated.editableWindowFocus?.kind == replacement)
    #expect(updated.editableWindowFocus?.meta == row.editableWindowFocus?.meta)
    #expect(updated.id == row.id)
  }

  @Test(arguments: [Kind.moveFocusToNextWindow, .moveFocusToPreviousWindow])
  func `stage manager saved action may only run manually`(_ kind: Kind) throws {
    let existing = focusRow(kind, name: "Stage Manager")
    let review = try #require(snapshot(existing: existing, assigned: true).file).activationReview()
    #expect(review.runnableWorkflows.map(\.id) == [Self.address.workflowID])
    #expect(review.keyboardActivations.isEmpty)
    #expect(review.applicationActivation == nil)
  }

  @Test func `unknown legacy window focus fields stay read only`() async throws {
    var existing = focusRow(.moveFocusToNextWindowGlobal, name: "Imported Focus")
    existing.legacyPayload = LegacyJSON("""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","future":true,
      "meta":{"id":"\(existing.id)","name":"Imported Focus","enabled":true}}}
    """)
    #expect(existing.editableWindowFocus == nil)
    let source = try snapshot(existing: existing)
    let id = existing.id
    await #expect(throws: Writer.SaveError.unsupportedWindowFocus) {
      try await Writer.prepareEdit(in: source) {
        try $0.setWindowFocus(at: Self.address, commandID: id, kind: .moveFocusToNextWindowDownwards)
      }
    }
  }

  @Test func `activation review keeps manual actions runnable and cycles bindable`() async throws {
    let existing = focusRow(.moveFocusToNextWindowGlobal)
    let source = try snapshot(existing: existing, assigned: true)
    let manual = try await Writer.prepareEdit(in: source) {
      try $0.setWindowFocus(at: Self.address, commandID: existing.id, kind: .moveFocusToPreviousWindowFront)
    }
    let manualFile = try #require(manual.document.file)
    #expect(manualFile.requiresActivationReview)
    #expect(manualFile.activationReview().runnableWorkflows.map(\.id) == [Self.address.workflowID])
    #expect(manualFile.activationReview().keyboardActivations.isEmpty)
    #expect(manualFile.activationReview().applicationActivation == nil)
    #expect(try manualFile.workflow(at: Self.address).keyboardActivation?.keyCode == 12)
    #expect(try manualFile.workflow(at: Self.address).applicationActivationBundleID == "com.example.Focus")

    let cycle = try await Writer.prepareEdit(in: manual.document) {
      try $0.setWindowFocus(at: Self.address, commandID: existing.id, kind: .moveFocusToPreviousWindowInStack)
    }
    let cycleFile = try #require(cycle.document.file)
    #expect(cycleFile.requiresActivationReview)
    #expect(cycleFile.activationReview().keyboardActivations.map(\.workflowID) == [Self.address.workflowID])
    #expect(cycleFile.activationReview().applicationActivation?.workflowID == Self.address.workflowID)
  }

  @Test func `window focus edit rejects stale configuration bytes`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()

    let row = focusRow(.moveFocusToNextWindowOnLeft)
    let source = try snapshot(existing: row)
    try source.source.write(to: location.url)
    let stale = try await Writer.prepareEdit(in: source) {
      try $0.setWindowFocus(at: Self.address, commandID: row.id, kind: .moveFocusToNextWindowOnRight)
    }
    let newer = try await Writer.prepareEdit(in: source) {
      try $0.setWindowFocus(at: Self.address, commandID: row.id, kind: .moveFocusToNextWindowInStack)
    }
    try Writer.save(newer, at: location)
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(stale, at: location) }
    #expect(try ConfigurationReader.read(from: location.url) == newer.document.source)
  }

  private func focusRow(_ kind: Kind, name: String = "Focus") -> ConfigurationDocument.CommandRow {
    let command = Command.WindowFocus(kind: kind, meta: .init(name: name))
    return .init(
      id: command.meta.id,
      name: name,
      isEnabled: true,
      kind: "windowFocusCommand",
      content: .windowFocus(command),
    )
  }

  private func snapshot(
    existing: ConfigurationDocument.CommandRow? = nil,
    assigned: Bool = false,
  ) throws -> ConfigurationDocument {
    let workflow = ConfigurationDocument.Workflow(
      id: Self.address.workflowID, name: "Focus", isEnabled: true, commands: existing.map { [$0] } ?? [],
      applicationActivationBundleID: assigned ? "com.example.Focus" : nil,
      keyboardActivation: assigned ? .init(keyCode: 12, modifiers: [.control]) : nil,
    )
    let group = ConfigurationDocument.Group(
      id: Self.address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
    )
    let file = ConfigurationFile(
      configurations: [.init(id: Self.address.configurationID, name: "Config", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }
}
