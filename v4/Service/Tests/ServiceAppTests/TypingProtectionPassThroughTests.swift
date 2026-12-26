#if DEBUG
import AppKit
import Carbon
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
extension TypingProtectionTests {
  @Test(arguments: [ModifierRemapping.Modifier.leftControl, .function], [false, true])
  func `an unmodified early pointer event preserves the pending tap`(
    modifier: ModifierRemapping.Modifier, scroll: Bool,
  ) throws {
    let fixture = try Fixture(wModifier: modifier, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let pointer = try #require(try fixture.pointer(at: 80, scroll: scroll))
    #expect(TypingProtection.isUnmodified(pointer.flags))
    #expect(fixture.input.posted.isEmpty)
    try fixture.expectSingleWTap(onReleaseAt: 150)
  }

  @Test(arguments: [ModifierRemapping.Modifier.leftControl, .function])
  func `scroll after the threshold still uses the modifier without typing W`(
    modifier: ModifierRemapping.Modifier,
  ) throws {
    let fixture = try Fixture(wModifier: modifier, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let pointer = try #require(try fixture.pointer(at: 130, scroll: true))
    let flags: CGEventFlags = modifier == .function ? .maskSecondaryFn : .maskControl
    #expect(pointer.flags.contains(flags))
    #expect(try fixture.edge(kVK_ANSI_W, at: 150, down: false) == nil)
    #expect(fixture.input.posted.map(\.keyCode) == [modifier.keyCode, modifier.keyCode])
    #expect(fixture.input.posted.map(\.type) == [.flagsChanged, .flagsChanged])
  }

  @Test(arguments: [80, 130] as [UInt64])
  func `a pointer event in a different frontmost app never uses or replays the pending key`(time: UInt64) throws {
    let fixture = try Fixture(wModifier: .leftControl, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let originalApp = fixture.input.app
    fixture.input.app = fixture.input.other
    let pointer = try #require(try fixture.pointer(at: time, scroll: true))
    #expect(TypingProtection.isUnmodified(pointer.flags))
    fixture.input.app = originalApp
    #expect(try fixture.edge(kVK_ANSI_W, at: 150, down: false) == nil)
    #expect(fixture.input.posted.isEmpty)
  }

  @Test(arguments: [80, 130] as [UInt64])
  func `a repeat of an already held key uses W only after its deadline`(delay: UInt64) throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_Q, at: 0) != nil)
    #expect(try fixture.edge(kVK_ANSI_W, at: 300) == nil)
    let repeated = try #require(try fixture.edge(kVK_ANSI_Q, at: 300 + delay, repeating: true))
    #expect(repeated.getIntegerValueField(.keyboardEventAutorepeat) == 1)
    if delay < 125 {
      #expect(TypingProtection.isUnmodified(repeated.flags))
      #expect(fixture.input.posted.isEmpty)
      try fixture.expectSingleWTap(onReleaseAt: 450)
    } else {
      #expect(repeated.flags.contains(.maskSecondaryFn))
      #expect(try fixture.edge(kVK_ANSI_W, at: 450, down: false) == nil)
      #expect(fixture.input.posted.map(\.keyCode) == [UInt16(kVK_Function), UInt16(kVK_Function)])
    }
    #expect(try fixture.edge(kVK_ANSI_Q, at: 460, down: false) != nil)
  }

  @Test(arguments: [NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_BRIGHTNESS_UP])
  func `a hardware control passing through with Tab remapping off leaves the tap pending`(key: Int32) throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    let auxiliary = try #require(NSEvent.otherEvent(
      with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
      data1: Int(key << 16 | NX_KEYDOWN << 8), data2: 0,
    )?.cgEvent)
    auxiliary.timestamp = fixture.started + 80_000_000
    auxiliary.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(fixture.tap.deliver(type: auxiliary.type, event: auxiliary) === auxiliary)
    #expect(fixture.input.posted.isEmpty)
    try fixture.expectSingleWTap(onReleaseAt: 150)
  }

  @Test(arguments: [80, 150] as [UInt64])
  func `reloading only the typing preference keeps the in-flight tap`(release: UInt64) async throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var document = typingTestDocument()
    try await fixture.reload(document, from: url)

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    document.typingProtectionEnabled = false
    try await fixture.reload(document, from: url)
    #expect(!fixture.runtime.multiInput.typingProtectionEnabled)
    #expect(try fixture.edge(kVK_ANSI_W, at: 60, down: false, source: 123) != nil)
    #expect(fixture.input.posted.isEmpty)
    try fixture.expectSingleWTap(onReleaseAt: release)
  }

  @Test
  func `enabling typing protection during a pending legacy press keeps its tap`() async throws {
    let fixture = try Fixture(enabled: false, wModifier: .function, history: 1000)
    defer { fixture.stop() }
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var document = typingTestDocument()
    document.typingProtectionEnabled = false
    try await fixture.reload(document, from: url)

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    document.typingProtectionEnabled = true
    try await fixture.reload(document, from: url)
    #expect(fixture.runtime.multiInput.typingProtectionEnabled)
    try fixture.expectSingleWTap(onReleaseAt: 80)
  }

  @Test
  func `a pointer event during secure input drops the pending tap even if secure input ends before key up`() throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    fixture.input.secure = true
    let pointer = try #require(try fixture.pointer(at: 80, scroll: true))
    #expect(TypingProtection.isUnmodified(pointer.flags))
    fixture.input.secure = false
    #expect(try fixture.edge(kVK_ANSI_W, at: 150, down: false) == nil)
    #expect(fixture.input.posted.isEmpty)
  }

  @Test(arguments: [false, true])
  func `reloading a remap change discards the old press even with a preference change`(changeTab: Bool) async throws {
    let fixture = try Fixture(wModifier: .function, history: 1000)
    defer { fixture.stop() }
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var document = typingTestDocument()
    try await fixture.reload(document, from: url)

    #expect(try fixture.edge(kVK_ANSI_W, at: 0) == nil)
    document.typingProtectionEnabled = false
    if changeTab {
      document.workflowHold = .init()
      document.workflowHold?.isEnabled = true
    } else {
      document.dualRoleRules?[0].tapKeyCode = UInt16(kVK_ANSI_V)
    }
    try await fixture.reload(document, from: url)
    #expect(try fixture.edge(kVK_ANSI_W, at: 150, down: false) == nil)
    #expect(fixture.input.posted.isEmpty)
  }

  private func typingTestDocument() -> ModifierRemapping.Document {
    .init(dualRoleRules: [
      .init(
        isEnabled: true, sourceKeyCode: UInt16(kVK_ANSI_W), tapKeyCode: UInt16(kVK_ANSI_W),
        holdModifier: .function, holdMilliseconds: 125,
      ),
    ], typingProtectionEnabled: true)
  }
}

@MainActor
private extension TypingProtectionTests.Fixture {
  func pointer(at time: UInt64, scroll: Bool) throws -> CGEvent? {
    let event = if scroll {
      CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)
    } else {
      CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)
    }
    let pointer = try #require(event)
    pointer.timestamp = started + time * 1_000_000
    pointer.flags = .maskNonCoalesced
    pointer.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return tap.deliver(type: pointer.type, event: pointer)
  }

  func expectSingleWTap(onReleaseAt time: UInt64) throws {
    #expect(try edge(kVK_ANSI_W, at: time, down: false) == nil)
    #expect(input.posted.map(\.keyCode) == [UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_W)])
    #expect(input.posted.map(\.type) == [.keyDown, .keyUp])
    #expect(input.posted.allSatisfy { TypingProtection.isUnmodified($0.flags) })
  }

  func reload(_ document: ModifierRemapping.Document, from url: URL) async throws {
    try JSONEncoder().encode(document).write(to: url, options: .atomic)
    await runtime.reload(from: url)
  }
}
#endif
