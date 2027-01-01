import Configuration
import Foundation
import KeyCodeSystem
import Testing
@testable import WorkflowEditor

enum TypedBindingFixture: CaseIterable {
  case unavailableKey, wildcard, wildcardUnavailable, resolved, resolvedChain

  var requiresPrintableKey: Bool {
    self == .resolved || self == .resolvedChain || self == .wildcard
  }

  func chords(resolvedKey: String) -> [[String: Any]] {
    switch self {
    case .unavailableKey: [["key": "No such key", "modifiers": ["r@"]]]
    case .wildcard: [["key": resolvedKey, "modifiers": ["r@", "fn"], "id": "prefix"], ["key": "any", "id": "terminal"]]
    case .wildcardUnavailable: [["key": "No such key", "modifiers": ["@"]], ["key": "any"]]
    case .resolved: [["key": resolvedKey, "modifiers": ["r$", "fn"], "id": "saved-key"]]
    case .resolvedChain: [["key": resolvedKey, "modifiers": ["r$", "fn"]], ["key": "Space"]]
    }
  }
}

@Test(arguments: [TypedBindingFixture.unavailableKey, .wildcardUnavailable])
@MainActor func `unresolvable typed bindings offer only safe removal`(fixture: TypedBindingFixture) async throws {
  try await withTypedBinding(fixture) { editor, location, draft, layout in
    let presentation = try #require(await editor.shortcutPresentation(layout: layout))
    let savedWorkflow = try #require(editor.selectedWorkflow)
    #expect(DetailSplit.unavailableTriggerExplanation(for: savedWorkflow, applicationRouteID: nil) == nil)
    #expect(presentation.bindingChords == nil)
    #expect(!presentation.canEditShortcut && !presentation.canEditSequence)
    let wildcard = fixture == .wildcardUnavailable
    #expect(presentation.bindingBlocker == (wildcard ? .wildcard : .unresolvedChords))
    #expect(presentation.canClearShortcut == !wildcard)
    #expect(presentation.canClearSequence == wildcard)
    let noLayout = try #require(await editor.shortcutPresentation(layout: nil))
    #expect(!noLayout.canClearShortcut && !noLayout.canClearSequence)
    #expect(noLayout.bindingBlocker == (wildcard ? .wildcard : .layoutUnavailable))
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      if wildcard {
        try await editor.saveKeyboardSequence(draft, sequence: .init(chords: [
          .init(keyCode: 35, modifiers: [.command]), .init(keyCode: 0, modifiers: []),
        ]))
      } else {
        try await editor.saveKeyboardShortcut(draft, keyCode: 35, modifiers: [.command])
      }
    }
    #expect(try ConfigurationReader.read(from: location.url) == draft.snapshot.source)
    if wildcard {
      try await editor.clearKeyboardSequence(draft)
    } else {
      try await editor.clearKeyboardShortcut(draft)
    }
    let file = try #require(ConfigurationReader.load(from: location.url).file)
    let workflow = try file.workflow(at: draft.address)
    #expect(workflow.keyboardBinding == nil && workflow.keyboardActivation == nil && file.requiresActivationReview)
    #expect(workflow.commands.map(\.id) == savedWorkflow.commands.map(\.id))
  }
}

@Test @MainActor func `editing a wildcard chain keeps its Any Key terminal`() async throws {
  try await withTypedBinding(.wildcard) { editor, location, draft, layout in
    let presentation = try #require(await editor.shortcutPresentation(layout: layout))
    #expect(presentation.canEditSequence && !presentation.canEditShortcut)
    let prefix = [ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord(
      keyCode: 2, modifiers: [.command, .function],
    )]
    await #expect(throws: ConfigurationWriter.SaveError.invalidKeyboardSequence) {
      try await editor.saveKeyboardSequence(draft, sequence: .init(chords: prefix, bundleIdentifier: "changed.app"))
    }
    #expect(try ConfigurationReader.read(from: location.url) == draft.snapshot.source)
    try await editor.saveKeyboardSequence(draft, sequence: .init(chords: prefix))
    let saved = try #require(ConfigurationReader.load(from: location.url).file)
    let binding = try #require(try saved.workflow(at: draft.address).keyboardBinding)
    #expect(binding.shortcuts.map(\.id) == ["prefix", "terminal"])
    #expect(binding.shortcuts.last?.key == "any")
    #expect(saved.requiresActivationReview)
  }
}

@Test @MainActor func `replacing a resolved binding preserves modifier sides and scope`() async throws {
  try await withTypedBinding(.resolved) { editor, location, draft, layout in
    let presentation = try #require(await editor.shortcutPresentation(layout: layout))
    let original = try #require(editor.selectedWorkflow)
    #expect(presentation.canEditShortcut && presentation.bindingBlocker == nil)
    #expect(presentation.bindingChords?.first?.keyCode == 0)

    try await editor.saveKeyboardShortcut(draft, keyCode: 2, modifiers: [.shift, .function])

    let file = try #require(ConfigurationReader.load(from: location.url).file)
    let reopened = try file.workflow(at: draft.address)
    #expect(reopened.bindingChords(layout: layout)?.first?.keyCode == 2)
    #expect(reopened.keyboardBinding?.shortcuts.first?.id == "saved-key")
    #expect(reopened.keyboardBinding?.shortcuts.first?.modifiers?.map(\.rawValue) == ["r$", "fn"])
    #expect(reopened.commands.map(\.id) == original.commands.map(\.id))
    #expect(file.configurations.first?.groups.first?.applicationRule == .allow(["example.app"]))
    #expect(reopened.importedKeyboardRoute == nil && reopened.keyboardActivation == nil)
    #expect(file.requiresActivationReview)
  }
}

@Test(arguments: [TypedBindingFixture.resolved, .resolvedChain], [false, true])
@MainActor func `resolved typed binding removal matches writer eligibility`(
  fixture: TypedBindingFixture, multipleConfigurations: Bool,
) async throws {
  try await withTypedBinding(
    fixture, multipleConfigurations: multipleConfigurations,
  ) { editor, location, draft, layout in
    let isSequence = fixture == .resolvedChain
    let presentation = try #require(await editor.shortcutPresentation(layout: layout))
    try #require(presentation.bindingChords?.count == (isSequence ? 2 : 1))
    #expect(presentation.canEditShortcut == !isSequence)
    #expect(presentation.canEditSequence == isSequence)
    #expect(presentation.canClearShortcut == (!multipleConfigurations && !isSequence))
    #expect(presentation.canClearSequence == (!multipleConfigurations && isSequence))

    let clear = isSequence ? editor.clearKeyboardSequence : editor.clearKeyboardShortcut
    if multipleConfigurations {
      await #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
        try await clear(draft)
      }
      #expect(try ConfigurationReader.read(from: location.url) == draft.snapshot.source)
    } else {
      try await clear(draft)
      let saved = try #require(ConfigurationReader.load(from: location.url).file)
      #expect(try saved.workflow(at: draft.address).keyboardBinding == nil)
      #expect(saved.requiresActivationReview)
    }
  }
}

@Test(arguments: [TypedBindingFixture.resolved, .resolvedChain])
@MainActor func `typed binding removal conflicts when layout changes before commit`(
  fixture: TypedBindingFixture,
) async throws {
  try await withTypedBinding(fixture) { editor, location, draft, layout in
    let manual = EditorConfiguration.ShellApprovalContext.manualURL(at: location)
    let keyboard = InlineShellApproval.keyboardApprovalURL(at: location)
    let manualBytes = Data("{\"entries\":[]}\n".utf8)
    let keyboardBytes = Data("{\n  \"entries\": []\n}\n".utf8)
    try manualBytes.write(to: manual)
    try keyboardBytes.write(to: keyboard)

    var checks = 0
    await #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try await editor.clearTypedKeyboardBinding(draft) { checkedLayout in
        #expect(checkedLayout.fingerprint == layout.fingerprint)
        checks += 1
        return checks == 1
      }
    }
    #expect(checks == 2)
    #expect(try ConfigurationReader.read(from: location.url) == draft.snapshot.source)
    #expect(try Data(contentsOf: manual) == manualBytes)
    #expect(try Data(contentsOf: keyboard) == keyboardBytes)
  }
}

@MainActor private func withTypedBinding(
  _ fixture: TypedBindingFixture, multipleConfigurations: Bool = false,
  check: (
    EditorConfiguration, ConfigurationLocation, EditorConfiguration.RenameDraft, KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws -> Void,
) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let original = try await ConfigurationWriter.prepareNextWindowWorkflow(in: nil, configurationID: nil, groupID: nil)
  let edit = try await ConfigurationWriter.prepareEdit(in: original.edit.document) { file in
    let row = try #require(try file.workflow(at: original.address).commands.first)
    try file.removeCommand(row.id, at: original.address)
    try file.setOpenCommand(at: original.address, commandID: nil, path: "/", application: nil)
  }
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let key = fixture.requiresPrintableKey ? try #require(layout.printableLabel(at: 0)) : ""
  let source = try bindingFixture(
    edit.document.source, chords: fixture.chords(resolvedKey: key), multipleConfigurations: multipleConfigurations,
  )
  try source.write(to: location.url)

  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }
  let deadline = ContinuousClock.now + .seconds(3)
  while editor.document == nil, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  editor.selectWorkflow(original.address.workflowID)
  let draft = try #require(editor.renameDraft())
  try await check(editor, location, draft, layout)
  observer.cancel()
  await observer.value
}

private func bindingFixture(
  _ bytes: Data, chords: [[String: Any]], multipleConfigurations: Bool,
) throws -> Data {
  var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
  var configurations = try #require(object["configurations"] as? [[String: Any]])
  var groups = try #require(configurations[0]["groups"] as? [[String: Any]])
  var workflows = try #require(groups[0]["workflows"] as? [[String: Any]])
  workflows[0]["keyboardBinding"] = ["shortcuts": chords]
  groups[0]["applicationScope"] = ["allowedBundleIdentifiers": ["example.app"]]
  groups[0]["workflows"] = workflows
  configurations[0]["groups"] = groups
  if multipleConfigurations {
    configurations.append(["id": "second", "name": "Second", "groups": []])
  }
  object["configurations"] = configurations
  object["schemaVersion"] = 2
  object["requiresActivationReview"] = true
  return try JSONSerialization.data(withJSONObject: object)
}
