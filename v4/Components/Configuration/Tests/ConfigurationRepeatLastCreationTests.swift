@testable import Configuration
import Foundation
import Testing

struct ConfigurationRepeatLastCreationTests {
  enum Activation: CaseIterable, Sendable {
    case none, ordinaryChord, modeChord, chordChain, application
  }

  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "repeat",
  )

  @Test(arguments: Activation.allCases)
  func `authored Repeat Last reopens as the existing standalone command`(activation: Activation) async throws {
    let original = try Self.snapshot(activation: activation)
    let addition = try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.appendRepeatLastWorkflow(at: Self.address)
    }
    let file = try #require(addition.document.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.first)
    #expect(workflow.commands.count == 1)
    #expect(row.name == "Repeat Last Workflow" && row.isEnabled == true && row.legacyPayload == nil)
    guard case let .repeatLastWorkflow(metadata) = row.content,
          case .repeatLastWorkflow = file.executionSupport(for: workflow)
    else {
      Issue.record("Expected the existing standalone Repeat Last execution plan")
      return
    }

    #expect(metadata.id == row.id && UUID(uuidString: metadata.id) != nil && metadata.isEnabled)
    #expect(!workflow.hasOnlyRepeatableCommands)
    #expect(file.requiresActivationReview == (activation != .none))
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [Self.address.workflowID])
    #expect(file.keyboardActivations(activeModeID: "test").map(\.workflowID) ==
      (activation == .ordinaryChord ? [Self.address.workflowID] : []))
    #expect(file.keyboardSequenceActivations().isEmpty)
    #expect(file.applicationActivation() == nil)

    // Check that creation preserves every saved field except the command array and approval state.
    var restored = file
    try restored.editWorkflow(at: Self.address) { $0.commands = [] }
    restored.requiresActivationReview = false
    #expect(try restored.encoded() == original.source)

    await #expect(throws: ConfigurationWriter.SaveError.repeatLastWorkflowRequiresEmptyWorkflow) {
      try await ConfigurationWriter.prepareEdit(in: addition.document) {
        try $0.appendRepeatLastWorkflow(at: Self.address)
      }
    }
  }

  @Test(arguments: [
    #"{"id":"opaque","name":"Unknown","isEnabled":true,"content":{"unsupported":{}}}"#,
    #"""
    {"id":"opaque","name":"Unknown","isEnabled":false,"content":{"unsupported":{}},"legacyPayload":"{\"unknown\":true}"}
    """#,
    #"""
    {"id":"disabled","name":"Disabled Open","isEnabled":false,"content":{"open":{"_0":{"path":"/Applications",\#
    "meta":{"id":"disabled","name":"Disabled Open","enabled":false}}}}}
    """#,
  ])
  func `Repeat Last availability and save both reject every saved row`(source: String) async throws {
    let row = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(source.utf8))
    let original = try Self.snapshot(commands: [row])
    let file = try #require(original.file)
    let expected = ConfigurationWriter.SaveError.repeatLastWorkflowRequiresEmptyWorkflow
    #expect(throws: expected) {
      try file.checkRepeatLastWorkflowEligibility(at: Self.address)
    }
    await #expect(throws: expected) {
      try await ConfigurationWriter.prepareEdit(in: original) {
        try $0.appendRepeatLastWorkflow(at: Self.address)
      }
    }
  }

  private static func snapshot(
    activation: Activation = .none, commands: [ConfigurationDocument.CommandRow] = [],
  ) throws -> ConfigurationDocument {
    var workflow = ConfigurationDocument.Workflow(
      id: address.workflowID,
      name: "Repeat",
      isEnabled: true,
      commands: commands,
    )
    switch activation {
    case .none: break
    case .ordinaryChord: workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
    case .modeChord: workflow.keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "test")
    case .chordChain:
      workflow.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: []),
      ])
    case .application: workflow.applicationActivationBundleID = "com.example.App"
    }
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
