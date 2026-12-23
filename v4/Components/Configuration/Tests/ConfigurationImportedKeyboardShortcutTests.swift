@testable import Configuration
import Foundation
import Testing

struct ImportedKeyboardShortcutTests {
  private let target = ConfigurationWriter.WorkflowAddress(
    configurationID: "config",
    groupID: "group",
    workflowID: "target",
  )
  private let other = ConfigurationWriter.WorkflowAddress(
    configurationID: "config",
    groupID: "group",
    workflowID: "other",
  )
  private let rawModes = #"[{"id":"mode","name":"Example Mode","isEnabled":true}]"#
  private let rawTrigger = #"{"keyboardShortcuts":{"shortcuts":[{"key":"P","modifiers":["@"]}]}}"#
  private let rawShortcuts = #"[{"key":"P","modifiers":["@"]}]"#
  private let rawCommand = #"""
  {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"focus","name":"Next Window",\#
  "enabled":true}}}
  """#

  @Test func `a new ordinary shortcut is saved pending review and preserves the import`() async throws {
    let imported = try await importedDocument()
    var file = try #require(imported.file)
    #expect(file.activationReview().keyboardActivations.isEmpty)

    // These fields were already dormant under configuration-level modes before the pilot.
    try file.editWorkflow(at: other) {
      $0.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
      $0.applicationActivationBundleID = "com.example.Dormant"
    }
    let dormant = try ConfigurationReader.parse(file.encoded())
    let approvedImport = try await ConfigurationWriter.prepareActivationApproval(in: dormant).document
    let approvedFile = try #require(approvedImport.file)
    #expect(approvedFile.keyboardActivations().isEmpty)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try approvedFile.checkKeyboardShortcutEligibility(at: other)
    }
    try approvedFile.checkKeyboardShortcutEligibility(at: target)

    let edited = try await ConfigurationWriter.prepareEdit(in: approvedImport) {
      try $0.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
    }.document
    let pending = try #require(edited.file)
    #expect(pending.requiresActivationReview)
    #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pending.workflowForRun(target.workflowID) }
    let review = pending.activationReview()
    #expect(review.legacyTriggerWorkflows.map(\.id) == [target.workflowID, other.workflowID])
    #expect(review.keyboardActivations.map(\.workflowID) == [target.workflowID])
    let route = try #require(review.keyboardActivations.first)
    #expect(route.chord.keyCode == 12 && route.chord.modifiers == [.control])
    #expect(route.chord.bundleIdentifier == nil && route.chord.modeID == nil && route.chord.consumesInput == nil)
    #expect(route.peek == nil)

    let approved = try await ConfigurationWriter.prepareActivationApproval(in: edited).document
    var active = try #require(approved.file)
    #expect(!active.requiresActivationReview)
    #expect(active.keyboardActivations().map(\.workflowID) == [target.workflowID])
    #expect(active.applicationActivation() == nil && active.keyboardSequenceActivations().isEmpty && active
      .keyboardModeIDs.isEmpty)
    let workflow = try active.workflow(at: target)
    #expect(workflow.keyboardActivation?.isImportedWorkflowShortcut == true)
    #expect(workflow.trigger?.source == rawTrigger)
    #expect(workflow.keyboardShortcuts?.source == rawShortcuts)
    #expect(workflow.commands[0].legacyPayload == nil && workflow.commands[0].editableWindowFocus != nil)
    #expect(active.configurations.first?.userModes?.source == rawModes)

    try active.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
    #expect(!active.requiresActivationReview)
    try active.setKeyboardShortcut(at: target, keyCode: 13, modifiers: [.control])
    #expect(active.requiresActivationReview)
    #expect(active.keyboardActivations().first?.chord.keyCode == 13)
    #expect(active.canClearKeyboardShortcut(at: target))
    try active.clearKeyboardShortcut(at: target)
    #expect(active.keyboardActivations().isEmpty)
    #expect(try active.workflow(at: target).trigger?.source == rawTrigger)
    #expect(active.requiresActivationReview)
  }

  @Test func `invalid and conflicting chords are rejected without changes`() async throws {
    let imported = try await importedDocument()
    var file = try #require(imported.file)
    try file.setKeyboardShortcut(at: other, keyCode: 12, modifiers: [.control])
    let baseline = try file.encoded()
    for (keyCode, modifiers): (UInt16, [ConfigurationDocument.Workflow.KeyboardActivation.Modifier]) in [
      (128, [.control]), (12, []), (12, [.shift]), (12, [.control, .control]),
    ] {
      #expect(throws: ConfigurationWriter.SaveError.invalidKeyboardShortcut) {
        try file.setKeyboardShortcut(at: target, keyCode: keyCode, modifiers: modifiers)
      }
    }
    for modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier] in [[.control], [.control, .function]] {
      #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
        try file.setKeyboardShortcut(at: target, keyCode: 12, modifiers: modifiers)
      }
    }
    #expect(try file.encoded() == baseline)
  }

  @Test(arguments: [#""rule":{"legacy":true},"#, #""userModes":[],"#, #""disabled":true,"#])
  func `raw group constraints keep the pilot dormant`(groupFields: String) async throws {
    let imported = try await importedDocument(groupFields: groupFields)
    var file = try #require(imported.file)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try file.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
    }
    try file.editWorkflow(at: target) {
      var chord = ConfigurationDocument.Workflow.KeyboardActivation(keyCode: 12, modifiers: [.control])
      chord.isImportedWorkflowShortcut = true
      $0.keyboardActivation = chord
    }
    #expect(file.activationReview().keyboardActivations.isEmpty)
  }

  @Test(arguments: [
    "multipleConfigurations",
    "nativeCommand",
    "duplicateID",
    "disabledWorkflow",
    "unsupported",
    "sequence",
    "mode",
  ])
  func `the pilot rejects workflows outside its supported shape`(variant: String) async throws {
    let imported = try await importedDocument()
    var file = try #require(imported.file)
    if variant == "multipleConfigurations" {
      file.configurations.append(.init(id: "second", name: "Second", groups: []))
    } else if variant == "duplicateID" {
      let workflow = try file.workflow(at: target)
      file.configurations[0].groups.append(.init(
        id: "duplicate", name: "Second Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
      ))
    } else {
      try file.editWorkflow(at: target) { workflow in
        switch variant {
        case "nativeCommand":
          workflow.trigger = nil
          workflow.keyboardShortcuts = nil
        case "disabledWorkflow": workflow.isEnabled = false
        case "unsupported": workflow.commands[0] = .init(
            id: "focus", name: "Unknown", isEnabled: true, kind: nil, content: .unsupported, legacyPayload: .init("{}"),
          )
        case "sequence": workflow.keyboardSequenceActivation = .init(chords: [
            .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: []),
          ])
        case "mode": workflow.keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "mode")
        default: Issue.record("Unexpected test case \(variant)")
        }
      }
    }
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try file.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
    }
    #expect(file.activationReview().keyboardActivations.isEmpty)
    #expect(file.keyboardSequenceActivations().isEmpty && file.keyboardModeIDs.isEmpty)
  }

  private func importedDocument(groupFields: String = "") async throws -> ConfigurationDocument {
    let workflows = [target, other]
      .map { address in
        """
        {"id":"\(address.workflowID)","name":"Example","trigger":\(rawTrigger),
        "keyboardShortcuts":\(rawShortcuts),"commands":[\(rawCommand)]}
        """
      }
      .joined(separator: ",")
    let data = Data("""
    [{"id":"config","name":"Example","userModes":\(rawModes),"groups":[
    {"id":"group","name":"Group",\(groupFields)"workflows":[\(workflows)]}]}]
    """.utf8)
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
    try data.write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let document = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    #expect(try Data(contentsOf: url) == data)
    return document
  }
}
