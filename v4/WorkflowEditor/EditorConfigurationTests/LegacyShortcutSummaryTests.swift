import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@MainActor
struct LegacyShortcutSummaryTests {
  @Test func `command labels replace raw kind fallbacks and keep custom names`() {
    let labels = [
      ("applicationCommand", "Application"),
      ("activateLastApplication", "Activate Last Application"),
      ("appFocus", "App Focus"),
      ("assignWorkspace", "Assign Workspace"),
      ("buttonPredicate", "UI Element Predicate"),
      ("builtInCommand", "Built-in Command"),
      ("bundledCommand", "Window Tidy"),
      ("dismissNotification", "Dismiss Notification"),
      ("inputSourceCommand", "Input Source"),
      ("keyboardCommand", "Keyboard Shortcut"),
      ("keyboardSequence", "Keyboard Sequence"),
      ("legacyUserMode", "User Mode"),
      ("menuBarCommand", "Menu Bar"),
      ("mouseCommand", "Mouse"),
      ("openCommand", "Open"),
      ("openNotification", "Open Notification"),
      ("openNotificationDetails", "Open Notification Details"),
      ("outputJXA", "Script Output"),
      ("previousWorkspace", "Previous Workspace"),
      ("repeatLastWorkflow", "Repeat Last Workflow"),
      ("runShortcut", "Run Shortcut"),
      ("runWorkflow", "Run Workflow"),
      ("selectionProducer", "Script Output"),
      ("scriptCommand", "Shell Script"),
      ("showNotificationCenter", "Show Notification Center"),
      ("systemCommand", "System Command"),
      ("textCommand", "Insert Text"),
      ("unresolvedCommandLine", "Interactive Command Line"),
      ("uiElementCommand", "UI Element"),
      ("userMode", "User Mode"),
      ("workspace", "Workspace"),
      ("moveWorkspace", "Move Workspace"),
      ("windowFocusCommand", "Window Focus"),
      ("windowManagementCommand", "Window Management"),
      ("windowTilingCommand", "Window Tiling"),
    ]
    for (kind, label) in labels {
      #expect(EditorCommandKindLabel.label(for: kind) == label)
    }
  }

  @Test func `display name fallbacks preserve custom names and label enum kinds`() throws {
    #expect(EditorCommandKindLabel.label(for: nil) == "Unsupported Command")
    #expect(EditorCommandKindLabel.unsupportedDescription(for: nil) == "Unsupported Command")
    #expect(EditorCommandKindLabel.unsupportedDescription(for: "scriptCommand") == "Unsupported Shell Script")
    #expect(EditorCommandKindLabel.displayPath(for: "Group › scriptCommand") == "Group › Shell Script")
    #expect(EditorCommandKindLabel.displayPath(for: "Group › My custom command") == "Group › My custom command")
    #expect(EditorCommandKindLabel.label(for: .shortcut) == "Shortcut")
    #expect(EditorCommandKindLabel.label(for: .prefix) == "Shortcut Prefix")
    #expect(EditorCommandKindLabel.label(for: .continuation) == "Shortcut Continuation")
    #expect(EditorCommandKindLabel.label(for: .workspace) == "Workspace")
    #expect(EditorCommandKindLabel.label(for: .wildcard) == "Wildcard Shortcut")

    let fallback = try commandRow(name: "scriptCommand", kind: "scriptCommand")
    let custom = try commandRow(name: "My custom script", kind: "scriptCommand")
    #expect(fallback.editorDisplayName == "Shell Script")
    #expect(custom.editorDisplayName == "My custom script")

    let focus = #"""
    {"windowFocus":{"_0":{"kind":"moveFocusToNextWindowGlobal",
    "meta":{"id":"command","name":"My focus","enabled":true}}}}
    """#
    let metadataFallback = try commandRow(name: "windowFocusCommand", kind: "windowFocusCommand", content: focus)
    let rawAction = try commandRow(
      name: "moveFocusToNextWindowGlobal", kind: "windowFocusCommand",
      content: focus.replacingOccurrences(of: "\"My focus\"", with: "\"moveFocusToNextWindowGlobal\""),
    )
    #expect(metadataFallback.editorDisplayName == "My focus")
    #expect(rawAction.editorDisplayName == "Next Window in Space")
  }

  @Test func `command approval status follows current eligibility and grants`() {
    #expect(EditorCommandApprovalStatus.resolve(.init(isReviewable: false)) == [.notRequired])
    #expect(EditorCommandApprovalStatus.resolve(.init(isReviewable: false, isUnsupported: true)) == [.unavailable])
    #expect(EditorCommandApprovalStatus.resolve(.init(isReviewable: true, isActive: false)) == [.disabled])
    #expect(
      EditorCommandApprovalStatus.resolve(.init(
        isReviewable: true, isActive: false, isManuallyApproved: true,
      )) == [.manualApproved],
    )
    #expect(EditorCommandApprovalStatus.resolve(.init(isReviewable: true, hasReview: false)) == [.unavailable])
    #expect(EditorCommandApprovalStatus.resolve(.init(isReviewable: true)) == [.manualRequired])
    #expect(
      EditorCommandApprovalStatus.resolve(.init(isReviewable: true, isManuallyApproved: true)) == [.manualApproved],
    )
    #expect(
      EditorCommandApprovalStatus.resolve(.init(
        isReviewable: true, hasKeyboardReview: true, isManuallyApproved: true,
      )) == [.keyboardRequired, .manualApproved],
    )
    #expect(
      EditorCommandApprovalStatus.resolve(.init(
        isReviewable: true, hasKeyboardReview: true, isKeyboardApproved: true,
      )) == [.keyboardApproved, .manualRequired],
    )
    #expect(
      EditorCommandApprovalStatus.resolve(.init(
        isReviewable: true, hasManualReview: false, hasKeyboardReview: true, isKeyboardApproved: true,
      )) == [.keyboardApproved],
    )
  }

  @Test func `typed shortcut labels preserve sides and reject oversized paths`() throws {
    let chord = #"{"key":"P","modifiers":["r@"]}"#
    func summary(_ entries: String) throws -> LegacyShortcutSummary? {
      let data = #"""
      {"id":"w","name":"W","isEnabled":true,"commands":[],"keyboardBinding":{"shortcuts":[\#(entries)]}}
      """#
      let workflow = try JSONDecoder().decode(ConfigurationDocument.Workflow.self, from: Data(data.utf8))
      return LegacyShortcutSummary(workflow: workflow)
    }
    #expect(try summary(chord + #",{"key":"Space"}"#)?.text == "Right Command + P, then Space")
    #expect(try summary(Array(repeating: chord, count: 17).joined(separator: ",")) == .unavailable)
  }

  @Test(arguments: [
    (#""keyboardShortcuts":[{"key":"P","modifiers":["@","$"]}]"#, "Left Command + Left Shift + P"),
    (
      #""trigger":{"keyboardShortcuts":[{"key":"é","modifiers":["r~"]},{"key":"⇥","modifiers":null}]}"#,
      "Right Option + é, then Tab",
    ),
    (
      #"""
      "trigger":{"keyboardShortcuts":{"passthrough":true,"shortcuts":[{"key":"←","modifiers":["fn"]}]}},\#
      "keyboardShortcuts":[{"key":"P"}]
      """#,
      "Fn + Left Arrow",
    ),
  ])
  func `Original shortcut uses retained v3 labels alongside a native shortcut`(
    fields: String,
    expected: String,
  ) async throws {
    var workflow = try await importedWorkflow(fields)
    #expect(workflow.keyboardActivation == nil)
    #expect(LegacyShortcutSummary(workflow: workflow)?.text == expected)

    let native = ConfigurationDocument.Workflow.KeyboardActivation(keyCode: 0, modifiers: [.control])
    workflow.keyboardActivation = native
    #expect(LegacyShortcutSummary(workflow: workflow)?.text == expected)
    #expect(workflow.keyboardActivation?.keyCode == native.keyCode)
    #expect(workflow.keyboardActivation?.modifiers == native.modifiers)
  }

  @Test(arguments: [
    #""trigger":{"keyboardShortcuts":{"holdDuration":0.5}}"#,
    #""keyboardShortcuts":[{"key":"A","modifiers":["unknown"]}]"#,
    #""keyboardShortcuts":[{"key":"A","modifiers":["@","@"]}]"#,
    #""keyboardShortcuts":[{"key":"A"},{"key":"\u202eB"}]"#,
    "\"keyboardShortcuts\":[\(Array(repeating: #"{"key":"A"}"#, count: 17).joined(separator: ","))]",
    "\"keyboardShortcuts\":[{\"key\":\"A\",\"id\":\"\(String(repeating: "x", count: 4096))\"}]",
  ])
  func `Invalid or oversized legacy shortcut is unavailable`(fields: String) async throws {
    let workflow = try await importedWorkflow(fields)
    #expect(LegacyShortcutSummary(workflow: workflow) == .unavailable)
  }

  @Test func `Unrelated legacy trigger has no shortcut summary`() async throws {
    let workflow = try await importedWorkflow(#""trigger":{"snippet":{"text":"fixture"}},"keyboardShortcuts":null"#)
    #expect(LegacyShortcutSummary(workflow: workflow) == nil)
  }

  @Test func `disabled original shortcut explains why import is unavailable`() async throws {
    var workflow = try await importedWorkflow(#""keyboardShortcuts":[{"key":"L","modifiers":["@","fn"]}]"#)
    #expect(DetailSplit.ShortcutImportControls.importBlocker(for: workflow) == nil)

    workflow.isEnabled = false
    #expect(
      DetailSplit.ShortcutImportControls.importBlocker(for: workflow) ==
        "Enable this workflow before importing its original shortcut.",
    )
  }

  @Test func `ambiguous original shortcut never displays a fallback owner`() async throws {
    var workflow = try await importedWorkflow(#""keyboardShortcuts":[{"key":"P"}]"#)
    func trigger(_ json: String) throws -> LegacyJSON {
      try JSONDecoder().decode(LegacyJSON.self, from: JSONEncoder().encode(json))
    }
    workflow.trigger = try trigger(#"{"keyboardShortcuts":[{"key":"x","key":"y"}]}"#)
    #expect(LegacyShortcutSummary(workflow: workflow) == .unavailable)
    workflow.trigger = try trigger(#"{"keyboardShortcuts":null}"#)
    #expect(LegacyShortcutSummary(workflow: workflow) == nil)
    workflow.trigger = try trigger(#"{"snippet":{"text":"fixture"}}"#)
    #expect(LegacyShortcutSummary(workflow: workflow)?.text == "P")
  }

  @Test func `Editor saves reviews and clears a replacement without changing the v3 archive`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let legacy = home.appending(path: "legacy.json")
    let archive = LegacyArchive()
    let data = archive.data
    try data.write(to: legacy, options: .withoutOverwriting)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let savedImport = try ConfigurationWriter.saveImport(imported, at: location, approveAll: true)

    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }
    try await checkInitial(editor, savedImport: savedImport)
    let draft = try #require(editor.renameDraft())
    #expect(editor.keyboardShortcutIssue(draft, keyCode: 12, modifiers: []) != nil)
    #expect(editor.keyboardShortcutIssue(draft, keyCode: 12, modifiers: [.control]) == nil)
    try await editor.saveKeyboardShortcut(draft, keyCode: 12, modifiers: [.control])
    let pending = try #require(editor.selectedWorkflow)
    #expect(editor.canEditKeyboardShortcut && editor.canClearKeyboardShortcut)
    #expect(editor.keyboardShortcutStatus(for: pending) == .pendingReview)
    #expect(LegacyShortcutSummary(workflow: pending) == .chords([["Left Command", "P"]]))
    let review = try #require(editor.activationDraft())
    let route = try #require(review.review.keyboardActivations.first)
    #expect(route.workflowID == "workflow" && route.chord.isImportedWorkflowShortcut == true)
    #expect(route.chord.keyCode == 12 && route.chord.modifiers == [.control])
    #expect(route.chord.bundleIdentifier == nil && route.chord.modeID == nil && route.excludedBundleIdentifiers.isEmpty)
    #expect(route.chord.consumesInput != true && route.peek == nil)
    #expect(try ConfigurationReader.load(from: location.url).file?.requiresActivationReview == true)
    try archive.check(at: location)
    try await approveAndClear(editor, review: review, location: location)
    try archive.check(at: location)
    #expect(try Data(contentsOf: legacy) == data)

    observer.cancel()
    await observer.value
  }

  private func checkInitial(_ editor: EditorConfiguration, savedImport: ConfigurationDocument) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document?.source != savedImport.source, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    editor.selectWorkflow("workflow")
    let initial = try #require(editor.selectedWorkflow)
    #expect(editor.canEditKeyboardShortcut)
    #expect(!editor.canClearKeyboardShortcut && !editor.canReviewActivation)
    #expect(initial.keyboardActivation == nil)
    #expect(LegacyShortcutSummary(workflow: initial) == .chords([["Left Command", "P"]]))
  }

  private func approveAndClear(
    _ editor: EditorConfiguration, review: EditorConfiguration.ActivationDraft, location: ConfigurationLocation,
  ) async throws {
    try await editor.approveActivation(review)
    let approved = try #require(editor.selectedWorkflow)
    #expect(editor.keyboardShortcutStatus(for: approved) == nil)
    #expect(!editor.canReviewActivation)
    let approvedFile = try #require(try ConfigurationReader.load(from: location.url).file)
    #expect(!approvedFile.requiresActivationReview)
    #expect(approvedFile.keyboardActivations().map(\.workflowID) == ["workflow"])

    let removal = try #require(editor.renameDraft())
    try await editor.clearKeyboardShortcut(removal)
    let cleared = try #require(editor.selectedWorkflow)
    #expect(cleared.keyboardActivation == nil && editor.canEditKeyboardShortcut && !editor.canClearKeyboardShortcut)
    #expect(LegacyShortcutSummary(workflow: cleared) == .chords([["Left Command", "P"]]))
    let clearedReview = try #require(editor.activationDraft())
    #expect(clearedReview.review.keyboardActivations.isEmpty)
    #expect(try ConfigurationReader.load(from: location.url).file?.requiresActivationReview == true)
  }
}

private func commandRow(
  name: String, kind: String, content: String = #"{"unsupported":{}}"#,
) throws -> ConfigurationDocument.CommandRow {
  try JSONDecoder().decode(
    ConfigurationDocument.CommandRow.self,
    from: Data(#"{"id":"command","name":"\#(name)","kind":"\#(kind)","content":\#(content)}"#.utf8),
  )
}

private struct LegacyArchive {
  let rawModes = #"[{"id":"mode","name":"Example Mode","isEnabled":true}]"#
  let rawTrigger = #"{"keyboardShortcuts":{"holdDuration":0.5,"shortcuts":[{"key":"P","modifiers":["@"]}]}}"#
  let rawShortcuts = #"[{"key":"P","modifiers":["@"]}]"#
  let rawCommand = #"""
  {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"focus","name":"Next Window",\#
  "enabled":true}}}
  """#
  var data: Data { Data("""
  [{"id":"config","name":"Config","userModes":\(rawModes),"groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Workflow","trigger":\(rawTrigger),"keyboardShortcuts":\(rawShortcuts),\
  "commands":[\(rawCommand)]}
  ]}]}]
  """.utf8)
  }

  func check(at location: ConfigurationLocation) throws {
    let saved = try ConfigurationReader.load(from: location.url)
    let configuration = try #require(saved.configurations.first)
    let workflow = try #require(configuration.groups.first?.workflows.first)
    #expect(configuration.userModes?.source == rawModes)
    #expect(workflow.isEnabled && workflow.trigger?.source == rawTrigger)
    #expect(workflow.keyboardShortcuts?.source == rawShortcuts)
    #expect(workflow.commands[0].legacyPayload == nil)
    #expect(workflow.commands[0].editableWindowFocus?.kind == .moveFocusToNextWindowGlobal)
  }
}

private func importedWorkflow(_ fields: String) async throws -> ConfigurationDocument.Workflow {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let data = Data("""
  [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"workflow","name":"Workflow",\(fields)}
  ]}]}]
  """.utf8)
  try data.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let document = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  return document.configurations[0].groups[0].workflows[0]
}
