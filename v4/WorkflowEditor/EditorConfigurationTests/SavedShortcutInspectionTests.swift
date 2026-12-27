@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
import Testing
@testable import WorkflowEditor

@Test(arguments: ["Swedish", "Swedish-Pro"])
@MainActor func `inspection resolves saved positions without using the active layout`(_ name: String) async throws {
  let current = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let us = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let source = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.\(name)").legacyShortcutLookup()
  let cases: [(KeyboardTriggers.Binding, [SavedShortcutInspection.Step])] = [
    (.init(shortcuts: [.init(key: "<", modifiers: [.leftShift, .leftCommand])]), [
      .chord(key: "<", code: 50, modifiers: [.leftShift, .leftCommand]),
    ]),
    (.init(shortcuts: [.init(key: "<", id: "prefix"), .init(key: "any", id: "terminal", modifiers: [])]), [
      .chord(key: "<", code: 50, modifiers: []), .anyKey,
    ]),
    (.init(shortcuts: [.init(key: "Space"), .init(key: "¨", modifiers: [.rightShift])]), [
      .chord(key: "Space", code: 49, modifiers: []), .chord(key: "¨", code: 30, modifiers: [.rightShift]),
    ]),
    (.init(shortcuts: [.init(key: "Ä")]), [.chord(key: "Ä", code: 39, modifiers: [])]),
  ]
  for (binding, expected) in cases {
    let workflow = ConfigurationDocument.Workflow(
      id: "saved", name: "Saved", isEnabled: false, commands: [], keyboardBinding: binding,
    )
    let presentation = try #require(await ShortcutPresentation.resolve(workflow: workflow, draft: nil, layout: us))
    #expect(presentation.inspectionBinding == binding)
    #expect(!presentation.canEditShortcut && !presentation.canEditSequence)
    #expect(SavedShortcutInspection.resolve(binding, layout: us) == nil)
    #expect(SavedShortcutInspection.resolve(binding, layout: source)?.steps == expected)
    #expect(SavedShortcutInspection.unresolvedBinding(in: workflow, layout: source) == nil)
    #expect(workflow.keyboardBinding == binding)
  }
  #expect(try KeyCodeSystem.Layout.ShortcutLookup.current().fingerprint == current.fingerprint)
}

@Test @MainActor func `inspection rejects incomplete paths and malformed wildcards`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let malformed: [[KeyboardTriggers.Binding.Chord]] = [
    [.init(key: "any")],
    [.init(key: "any"), .init(key: "Space")],
    [.init(key: "Space"), .init(key: "any", modifiers: [.leftCommand])],
  ]
  for chords in malformed {
    let binding = KeyboardTriggers.Binding(shortcuts: chords)
    let workflow = ConfigurationDocument.Workflow(
      id: "saved", name: "Saved", isEnabled: true, commands: [], keyboardBinding: binding,
    )
    #expect(SavedShortcutInspection.unresolvedBinding(in: workflow, layout: nil) == nil)
    #expect(SavedShortcutInspection.resolve(binding, layout: layout) == nil)
  }
  let incomplete = KeyboardTriggers.Binding(shortcuts: [.init(key: "Space"), .init(key: "Unknown"), .init(key: "any")])
  #expect(SavedShortcutInspection.resolve(incomplete, layout: layout) == nil)
}
