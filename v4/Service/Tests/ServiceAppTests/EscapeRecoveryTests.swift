import Carbon
import CoreGraphics
import Foundation
import IOKit.hidsystem
import KeyboardTriggers
import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
private final class EscapeFixture {
  var escape = ModifierRemapInput()
  var delivery = ModifierRemapping.OutputDelivery()
  var postedEscape: [ModifierRemapping.Event] = []
  var failEscape: ModifierRemapping.Event?
  var failed = false
  let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)

  init() {
    _ = escape.session.updateRule(.init(
      source: .escape,
      tapKeyCode: ModifierRemapInput.source,
      holdModifier: .leftControl,
      holdDuration: .milliseconds(200),
    ))
  }

  func send(
    _ code: UInt16,
    _ phase: ModifierRemapping.Event.Phase,
    _ milliseconds: Int,
    flags: CGEventFlags = [],
    timestamp: UInt64? = nil,
  ) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: phase != .up))
    event.flags = flags
    if let timestamp { event.timestamp = timestamp }
    return router.route(event, type: event.type) { input in
      let result = escape.route(input, at: .milliseconds(milliseconds), delivery: &delivery) { edge, _ in
        if edge == self.failEscape { throw CocoaError(.userCancelled) }
        self.postedEscape.append(edge)
      }
      failed = failed || result.failed
      return result.forwards ? .passThrough : .suppress
    } != nil
  }
}

@MainActor
@Test(arguments: [false, true])
func `failed Escape posting still consumes the hardware release`(hold: Bool) throws {
  let fixture = EscapeFixture()
  let escape = ModifierRemapInput.source
  #expect(try !fixture.send(escape, .down, 0))
  if hold { #expect(try fixture.send(UInt16(kVK_ANSI_A), .down, 20)) }
  fixture.failEscape = hold
    ? .init(keyCode: ModifierRemapInput.control.keyCode, phase: .up)
    : .init(keyCode: escape, phase: .down)
  #expect(try !fixture.send(escape, .up, 40))
  #expect(fixture.failed)
}

@MainActor
@Test func `arming Escape baselines held Escape and Control`() throws {
  let fixture = EscapeFixture()
  let escape = ModifierRemapInput.source
  let control = ModifierRemapInput.control.keyCode
  let controlFlags = try #require(ModifierRemapInput.control.replacingPressedState(in: [], with: true))
  fixture.escape.arm(held: [escape, control], flags: controlFlags, at: 0, streamGap: false)
  #expect(try fixture.send(escape, .down, 0, flags: controlFlags))
  #expect(try fixture.send(escape, .up, 10, flags: controlFlags))
  #expect(try !fixture.send(escape, .down, 20, flags: controlFlags))
  #expect(try fixture.send(UInt16(kVK_ANSI_A), .down, 30, flags: controlFlags))
  #expect(try !fixture.send(escape, .up, 40, flags: controlFlags))
  #expect(fixture.postedEscape.isEmpty)
}

@MainActor
@Test func `rearming after a gap drops stale ownership and never interprets queued downs as new remaps`() throws {
  let fixture = EscapeFixture()
  let escape = ModifierRemapInput.source
  #expect(try !fixture.send(escape, .down, 10))
  fixture.escape.arm(held: [], flags: [], at: 100)
  #expect(try !fixture.send(escape, .down, 30, timestamp: 99))
  #expect(try !fixture.send(escape, .up, 50, timestamp: 102))
  #expect(fixture.postedEscape.isEmpty)
}

@MainActor
@Test func `rearming on the same tap retains releases queued beyond the physical snapshot`() throws {
  let fixture = EscapeFixture()
  let escape = ModifierRemapInput.source
  #expect(try !fixture.send(escape, .down, 10))
  fixture.escape.arm(held: [], flags: [], at: 100, streamGap: false)
  #expect(try !fixture.send(escape, .up, 30, timestamp: 102))
  #expect(fixture.postedEscape.isEmpty)
}

@MainActor
@Test(arguments: ["com.zenangst.Keyboard-Cowboy", "com.zenangst.Keyboard-Cowboy.development"])
func `both v3 bundle identifiers block startup and turn off remapping on a late launch`(id: String) {
  var running: String?
  let runtime = ModifierRemapRuntime(keyboard: KeyboardActivation(), isV3Running: {
    ModifierRemapRuntime.hasRunningV3 { $0 == running }
  })
  let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
  running = id
  runtime.enable(from: url)
  #expect(!runtime.isOptedIn)

  running = nil
  runtime.enable(from: url)
  #expect(runtime.isOptedIn)
  running = id
  runtime.checkForV3Launch()
  #expect(!runtime.isOptedIn)
}

@MainActor
@Test func `workflow and remapping defaults persist independently and the launch flag does not persist`() throws {
  let suite = "ServicePreferencesTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let preferences = ServicePreferences(defaults: defaults)
  #expect(preferences.workflowsEnabled)
  #expect(!preferences.remappingRequested)
  preferences.requestRemappingForLaunch()
  #expect(preferences.remappingRequested)
  #expect(!ServicePreferences(defaults: defaults).remappingRequested)

  preferences.setWorkflowsEnabled(false)
  preferences.setRemappingEnabled(true)
  let reopened = ServicePreferences(defaults: defaults)
  #expect(!reopened.workflowsEnabled)
  #expect(reopened.remappingRequested)
  reopened.setRemappingEnabled(false)
  #expect(!ServicePreferences(defaults: defaults).workflowsEnabled)
  #expect(!ServicePreferences(defaults: defaults).remappingRequested)
}

@MainActor
@Test func `generated keystrokes default to system wide and remember the selected delivery`() throws {
  let suite = "KeystrokeDeliveryTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let preferences = ServicePreferences(defaults: defaults)
  #expect(preferences.keystrokeDelivery == .systemWide)
  preferences.setKeystrokeDelivery(.originalApp)
  #expect(ServicePreferences(defaults: defaults).keystrokeDelivery == .originalApp)
}
