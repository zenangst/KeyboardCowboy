#if DEBUG
import AppKit
import Carbon
@testable import Configuration
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
extension HeldDesktopTests {
  private struct SpaceShortcutContext {
    let document: ConfigurationDocument
    let input: DesktopInput
    let keyboard: KeyboardActivation
    let runtime: ModifierRemapRuntime
    let tap: MachPortSystem.EventTap.Context
    let key: Int
  }

  @Test(arguments: [kVK_ANSI_H, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L])
  func `S hold routes HJKL to the saved previous and next Space claims`(key: Int) async throws {
    let document = try await spaceShortcutDocument()
    let input = try DesktopInput()
    let keyboard = input.makeKeyboard()
    let runtime = input.makeRuntime(keyboard)
    var hold = ModifierRemapping.Document.WorkflowHold()
    hold.isEnabled = true
    runtime.applyWorkflowHold(hold)
    let tap = try #require(input.context)
    defer { keyboard.stop(); runtime.stop() }
    let context = SpaceShortcutContext(
      document: document, input: input, keyboard: keyboard, runtime: runtime, tap: tap, key: key,
    )
    try await verifySpaceShortcut(context)
  }

  private func verifySpaceShortcut(_ context: SpaceShortcutContext) async throws {
    let (document, input, keyboard, runtime, tap, key) = (
      context.document, context.input, context.keyboard, context.runtime, context.tap, context.key,
    )
    var actions: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { input.app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .space(.adjacent(.previous, wrap: true)): actions.append("previous")
        case .space(.adjacent(.next, wrap: true)): actions.append("next")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do {
          _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
        } catch { Issue.record(error) }
      },
    )

    let override = try activateSpaceOverride(context)
    #expect(runtime.multiInput.shortcutOverride(for: UInt16(key)) == .matched(override))
    #expect(try input.edge(tap, key, true, flags: [.maskNonCoalesced, .maskCommand]) == nil)
    _ = try input.edge(tap, key, false)
    #expect(try input.edge(tap, kVK_ANSI_S, false) == nil)
    let deadline = ContinuousClock.now + .seconds(2)
    while actions.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(actions == [[kVK_ANSI_H, kVK_ANSI_K].contains(key) ? "previous" : "next"])
  }

  private func activateSpaceOverride(_ context: SpaceShortcutContext) throws
    -> ModifierRemapping.Document.DualRoleRule.ShortcutOverride {
    let (input, runtime, tap, key) = (context.input, context.runtime, context.tap, context.key)
    let output = [kVK_ANSI_H, kVK_ANSI_K].contains(key) ? kVK_ANSI_Semicolon : kVK_ANSI_Quote
    let override = ModifierRemapping.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(key), outputKeyCode: UInt16(output), modifiers: [.function],
    )
    let rule = try #require(ModifierRemapping.Rule(
      source: .keyCode(UInt16(kVK_ANSI_S)),
      tapKeyCode: UInt16(kVK_ANSI_S),
      holdModifier: .leftControl,
      holdDuration: .milliseconds(100),
      shortcutOverrides: [override],
    ))
    _ = runtime.multiInput.install([rule])
    #expect(try input.edge(tap, kVK_ANSI_S, true) == nil)
    runtime.multiTimer?.cancel()
    runtime.multiTimer = nil
    _ = runtime.multiInput.advance(to: runtime.epoch.duration(to: runtime.clock.now) + .milliseconds(100))
    return override
  }

  private func spaceShortcutDocument() async throws -> ConfigurationDocument {
    let rows = [("previous", ";"), ("next", "'")].map { id, key in
      #"""
      {"id":"\#(id)","name":"\#(id)","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"\#(key)",\#
      "modifiers":["fn"]}],"allowRepeat":false}}}
      """#
    }
    let source = #"""
    [{"id":"config","name":"Config","groups":[{"id":"spaces","name":"Spaces","workflows":[\#(rows.joined(
      separator: ",",
    ))]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["spaces"]
    let actions: [(String, ConfigurationDocument.CommandRow.Content)] = [
      ("previous", .navigation(.previousSpace(wrap: true), metadata: .init(id: "previous"))),
      ("next", .navigation(.nextSpace(wrap: true), metadata: .init(id: "next"))),
    ]
    for (id, action) in actions {
      let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == id })
      file.configurations[0].groups[0].workflows[
        index,
      ].commands = [.init(id: id, name: id, isEnabled: true, kind: nil, content: action)]
    }
    await file.migrateLegacyKeyboardTriggers()
    return try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
      .document
  }
}
#endif
