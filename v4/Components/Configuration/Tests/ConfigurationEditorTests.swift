import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

enum EditorFixture {
  typealias Writer = ConfigurationWriter
  typealias Workflow = ConfigurationDocument.Workflow
  typealias Chord = Workflow.KeyboardActivation
  typealias Chain = Workflow.KeyboardSequenceActivation

  static let target = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "target")
  static let app = "com.example.Editor"

  static func snapshot(
    chord: Chord? = nil, commands: [ConfigurationDocument.CommandRow] = Workflow.nextWindow.commands,
    others: [Workflow] = [],
  ) throws -> ConfigurationDocument {
    let workflow = Workflow(
      id: target.workflowID,
      name: "Target",
      isEnabled: true,
      commands: commands,
      keyboardActivation: chord,
    )
    let group = ConfigurationDocument.Group(
      id: "group",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow] + others,
    )
    let file = ConfigurationFile(
      configurations: [.init(id: "config", name: "Configuration", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }

  static func workflowCall(to workflowID: String, kind: String = "runWorkflow") -> ConfigurationDocument.CommandRow {
    .init(
      id: "call", name: "Run Workflow", isEnabled: false, kind: kind,
      content: .runWorkflow(.init(
        workflowID: workflowID,
        meta: .init(id: "call", name: "Run Workflow", isEnabled: false),
      )),
    )
  }

  static func shortcut(
    _ document: ConfigurationDocument, keyCode: UInt16, modifiers: [Chord.Modifier] = [.control],
  ) async throws -> Writer.Edit {
    try await Writer.prepareEdit(in: document) {
      try $0.setKeyboardShortcut(at: target, keyCode: keyCode, modifiers: modifiers)
    }
  }

  static func chain(_ document: ConfigurationDocument, _ sequence: Chain) async throws -> Writer.Edit {
    try await Writer.prepareEdit(in: document) {
      try $0.setKeyboardSequence(at: target, sequence: sequence)
    }
  }

  @concurrent static func save(_ edit: Writer.Edit, at location: ConfigurationLocation) async throws -> Bool {
    do {
      try Writer.save(edit, at: location)
      return true
    } catch Writer.SaveError.conflict {
      return false
    }
  }
}
