@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing
@testable import WorkflowEditor

@MainActor
struct StagedShortcutPresentationTests {
  enum Binding: CaseIterable {
    case single, chain, unavailable, unavailableChain, wildcard

    var shortcuts: [KeyboardTriggers.Binding.Chord] {
      let resolved = KeyboardTriggers.Binding.Chord(key: "Space", modifiers: [.leftCommand])
      let unknown = KeyboardTriggers.Binding.Chord(key: "No such key", modifiers: [.leftCommand])
      return switch self {
      case .single: [resolved]
      case .chain: [resolved, .init(key: "Space")]
      case .unavailable: [unknown]
      case .unavailableChain: [unknown, .init(key: "any")]
      case .wildcard: [resolved, .init(key: "any")]
      }
    }
  }

  @Test(arguments: Binding.allCases, [false, true])
  func `typed edit state arrives before validated removal`(binding: Binding, secondConfiguration: Bool) async throws {
    let fixture = try fixture(binding, secondConfiguration: secondConfiguration)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let isSequence = binding.shortcuts.count > 1
    let editsChain = binding == .chain || (binding == .wildcard && !secondConfiguration)
    var initial: ShortcutPresentation?
    let complete = try #require(await ShortcutPresentation.resolve(
      workflow: fixture.row, draft: fixture.draft, layout: layout,
    ) {
      initial = $0
      return true
    })
    let first = try #require(initial)
    #expect(first.canEditShortcut == (binding == .single))
    #expect(first.canEditSequence == editsChain)
    #expect(!first.canClearShortcut && !first.canClearSequence)
    #expect(first.canEditShortcut == complete.canEditShortcut && first.canEditSequence == complete.canEditSequence)
    #expect(first.bindingBlocker == complete.bindingBlocker)
    #expect(first.bindingChords?.map(\.keyCode) == complete.bindingChords?.map(\.keyCode))
    #expect(first.wildcardPrefix?.map(\.keyCode) == complete.wildcardPrefix?.map(\.keyCode))
    #expect(first.inspectionBinding == complete.inspectionBinding)
    #expect(complete.canClearShortcut == (!secondConfiguration && !isSequence))
    #expect(complete.canClearSequence == (!secondConfiguration && isSequence))
  }

  @Test func `missing layout never advertises typed removal`() async throws {
    let fixture = try fixture(.unavailable)
    let result = try #require(await ShortcutPresentation.resolve(
      workflow: fixture.row, draft: fixture.draft, layout: nil,
    ) { _ in
      Issue.record("A layout is required for typed removal validation")
      return false
    })
    #expect(result.bindingBlocker == .layoutUnavailable)
    #expect(!result.canClearShortcut && !result.canClearSequence)
  }

  @Test(arguments: [false, true])
  func `obsolete or cancelled initial publication stops removal validation`(cancel: Bool) async throws {
    let fixture = try fixture(.single)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    var published = false
    let result = await ShortcutPresentation.resolve(workflow: fixture.row, draft: fixture.draft, layout: layout) { _ in
      published = true
      if cancel { withUnsafeCurrentTask { $0?.cancel() } }
      return cancel
    }
    #expect(published)
    #expect(result == nil)
  }

  @Test func `changing the selection during publication discards the completed shortcut`() async throws {
    let fixture = try fixture(.single)
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    try fixture.draft.snapshot.source.write(to: location.url)
    let editor = EditorConfiguration()
    let observation = Task { await editor.watchConfiguration(at: location) }
    defer { observation.cancel() }
    let deadline = ContinuousClock.now + .seconds(3)
    while editor.document == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    editor.selectWorkflow(fixture.row.id)
    try #require(editor.renameDraft() != nil)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()

    let result = await editor.shortcutPresentation(layout: layout) { initial in
      #expect(initial.canEditShortcut && !initial.canClearShortcut)
      editor.selectWorkflows([])
      return true
    }

    #expect(editor.selectedWorkflow == nil)
    #expect(result == nil)
    #expect(try Data(contentsOf: location.url) == fixture.draft.snapshot.source)
    observation.cancel()
    await observation.value
  }

  private func fixture(
    _ binding: Binding, secondConfiguration: Bool = false,
  ) throws -> (row: ConfigurationDocument.Workflow, draft: EditorConfiguration.RenameDraft) {
    let row = ConfigurationDocument.Workflow(
      id: "workflow", name: "Workflow", isEnabled: false, commands: [],
      keyboardBinding: .init(shortcuts: binding.shortcuts),
    )
    var group = ConfigurationDocument.Group(
      id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: false, workflows: [row],
    )
    group.applicationScope = .init(.allow(["example.app"]), id: nil)
    var file = ConfigurationFile(configurations: [.init(id: "config", name: "Config", groups: [group])])
    if secondConfiguration { file.configurations.append(.init(id: "other", name: "Other", groups: [])) }
    file.schemaVersion = ConfigurationFile.nativeVersion
    let snapshot = try ConfigurationReader.parse(file.encoded())
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: row.id)
    return (row, .init(address: address, snapshot: snapshot, name: row.name))
  }
}
