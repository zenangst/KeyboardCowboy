import AppKit
import Commands
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

extension LegacyKeyboardMigrationTests {
  @Test func `different physical shortcut five milliseconds after last focused window is busy-dropped`() async throws {
    let file = try await busyWindowDocument()
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    let lastKey = try #require(routes["last"]?.keys.first)
    let otherKey = try #require(routes["other"]?.keys.first)
    let (keyboard, tap) = try playbackKeyboard(RepeatTestApplication())
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls: [String] = []
    var finish: CheckedContinuation<Void, Never>?
    defer { finish?.resume() }
    try keyboard.replace(
      from: ConfigurationReader.parse(file.encoded()),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in
        calls.append(id)
        if id == "last" { await withCheckedContinuation { finish = $0 } }
      },
      runMatchedMenu: { id, _ in calls.append(id) },
    )
    #expect(try busyDropEvent(lastKey, down: true, tap: tap))
    let deadline = ContinuousClock.now + .seconds(1)
    while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    try #require(calls == ["last"] && finish != nil)
    try await Task.sleep(for: .milliseconds(5))
    #expect(try busyDropEvent(otherKey, down: true, tap: tap))
    #expect(try busyDropEvent(otherKey, down: false, tap: tap))
    _ = try busyDropEvent(lastKey, down: false, tap: tap)
    finish?.resume()
    finish = nil
    await keyboard.pending?.value
    #expect(keyboard.pending == nil)
    #expect(calls == ["last"])
  }

  private func busyWindowDocument() async throws -> ConfigurationFile {
    let command = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"step","name":"Step","enabled":true}}}
    """#
    let options = #""allowRepeat":false,"#
    let draft = try await imported([
      row("last", #"{"key":",","modifiers":["fn"]}"#, command: command, options: options),
      row("other", #"{"key":"x","modifiers":["fn"]}"#, command: command, options: options),
    ])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["g"]
    file.configurations[0].groups[0].workflows[0].commands = [.init(
      id: "last", name: "Last Focused Window", isEnabled: true, kind: nil,
      content: .navigation(.lastFocusedWindow(acrossSpaces: true), metadata: .init(id: "last")),
    )]
    file.configurations[0].groups[0].workflows[1].commands = [.init(
      id: "other", name: "Previous Window in Stack", isEnabled: true, kind: nil,
      content: .windowFocus(.init(kind: .moveFocusToPreviousWindowInStack, meta: .init(id: "other"))),
    )]
    await file.migrateLegacyKeyboardTriggers()
    file.requiresActivationReview = false
    return file
  }

  private func busyDropEvent(
    _ key: ConfigurationFile.ImportedKeyboardRoute.Key,
    down: Bool,
    tap: MachPortSystem.EventTap.Context,
  ) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return tap.deliver(type: event.type, event: event) == nil
  }
}
