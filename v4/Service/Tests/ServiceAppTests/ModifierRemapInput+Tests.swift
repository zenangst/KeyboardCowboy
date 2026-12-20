import Carbon
import CoreGraphics
import Foundation
import IOKit.hidsystem
import KeyboardTriggers
import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

private typealias Remap = ModifierRemapping
private let source = ModifierRemapInput.source
private let control = ModifierRemapInput.control
private let physicalControl: CGEventFlags = [.maskControl, .init(rawValue: UInt64(NX_DEVICELCTLKEYMASK))]

private func fixture() throws -> ModifierRemapInput {
  var input = ModifierRemapInput()
  let rule = Remap.Rule(
    source: .escape, tapKeyCode: source, holdModifier: control, holdDuration: .milliseconds(200),
  )
  _ = input.session.updateRule(rule)
  return input
}

@Test func `service only accepts the enabled escape control rule`() {
  #expect(ModifierRemapInput.supportedRule(in: .init()) == nil)
  var mapping = Remap.Document.Mapping(
    isEnabled: false, source: .escape, tapKeyCode: source, holdModifier: control, holdMilliseconds: 350,
  )
  #expect(ModifierRemapInput.supportedRule(in: .init(mapping: mapping)) == nil)
  mapping.isEnabled = true
  #expect(ModifierRemapInput.supportedRule(in: .init(mapping: mapping))?.holdDuration == .milliseconds(350))
  mapping.holdModifier = .rightControl
  #expect(ModifierRemapInput.supportedRule(in: .init(mapping: mapping)) == nil)
}

@Test func `service remap suppresses escape and produces one tap pair`() throws {
  var input = try fixture()
  let down = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  #expect(down == .init(forwardsInput: false))
  let up = try input.receive(code: source, type: .keyUp, repeat: false, flags: [], at: .milliseconds(30))
  #expect(up == .init(
    output: [.init(keyCode: source, phase: .down), .init(keyCode: source, phase: .up)],
    forwardsInput: false
  ))
}

@Test func `service remap projects early chord and disabling drops stale escape release`() throws {
  var input = try fixture()
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  let chord = try input.receive(
    code: UInt16(kVK_ANSI_A),
    type: .keyDown,
    repeat: false,
    flags: [.maskShift],
    at: .milliseconds(30)
  )
  #expect(chord.output == [.init(keyCode: control.keyCode, phase: .down)])
  #expect(chord.forwardsInput)
  let pressed = physicalControl.union(.maskShift)
  for event in chord.output { try input.submit(event) { _, flags in #expect(flags == pressed) } }
  #expect(input.forwardedFlags == pressed)
  for event in input.session.updateRule(nil) {
    try input.submit(event) { _, flags in #expect(flags == .maskShift) }
  }
  #expect(!input.logicalControl)
  #expect(input.session.awaitsSuppressedRelease)
  let staleUp = try input.receive(code: source, type: .keyUp, repeat: false, flags: [], at: .milliseconds(80))
  #expect(staleUp == .init(forwardsInput: false))
  #expect(!input.session.awaitsSuppressedRelease)
}

@Test(arguments: [false, true])
func `disabling drains held escape even after a failed cleanup`(cleanupFails: Bool) throws {
  enum PostFailure: Error { case denied }

  var input = try fixture()
  var delivery = Remap.OutputDelivery()
  let router = MachPortSystem.EventRouter(syntheticSignature: 1)
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  try delivery.send(input.session.advance(to: .milliseconds(200))) { event in
    try input.submit(event) { _, _ in }
  }
  _ = input.session.updateRule(nil)
  if cleanupFails {
    #expect(throws: PostFailure.self) { try delivery.recover { _ in throw PostFailure.denied } }
  } else {
    try delivery.recover { event in try input.submit(event) { _, _ in } }
  }

  func route(down: Bool) throws -> CGEvent? {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: source, keyDown: down))
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    return router.route(event, type: event.type) { raw in
      let decision = input.route(raw, at: .milliseconds(300), draining: true, delivery: &delivery) { _, _ in
        Issue.record("Draining Escape must not post replacement input")
      }
      #expect(!decision.failed)
      return decision.forwards ? .passThrough : .suppress
    }
  }

  #expect(try route(down: true) == nil)
  #expect(input.session.awaitsSuppressedRelease)
  #expect(try route(down: false) == nil)
  #expect(!input.session.awaitsSuppressedRelease)
}

@MainActor
@Test func `service remap opt in is off by default and can be canceled`() {
  let runtime = ModifierRemapRuntime(keyboard: KeyboardActivation(), isV3Running: { false })
  // Cancel before the watch can load anything; no configuration file or tap is needed.
  let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
  #expect(!runtime.isOptedIn)
  runtime.enable(from: url)
  #expect(runtime.isOptedIn)
  runtime.disable()
  #expect(!runtime.isOptedIn)
  #expect(!runtime.isDraining)
  #expect(runtime.status == "Modifier remaps are off")
}

@MainActor
@Test
func `Running Keyboard Cowboy v3 blocks modifier remap opt-in`() {
  let runtime = ModifierRemapRuntime(keyboard: KeyboardActivation(), isV3Running: { true })
  runtime.enable()
  #expect(!runtime.isOptedIn)
  #expect(runtime.status.contains("Quit Keyboard Cowboy v3"))
}

@Test func `service remap transfers control to an overlapping physical press`() throws {
  var input = try fixture()
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  for event in input.session.advance(to: .milliseconds(200)) {
    try input.submit(event) { _, flags in #expect(flags == physicalControl) }
  }
  let down = try input.receive(
    code: control.keyCode,
    type: .flagsChanged,
    repeat: false,
    flags: physicalControl,
    at: .milliseconds(300)
  )
  #expect(!down.forwardsInput)
  let release = try input.receive(
    code: source,
    type: .keyUp,
    repeat: false,
    flags: physicalControl,
    at: .milliseconds(400)
  )
  for event in release.output {
    try input.submit(event) { _, _ in Issue.record("Do not post a release while physical Control is held") }
  }
  #expect(!input.logicalControl)
  let up = try input.receive(
    code: control.keyCode,
    type: .flagsChanged,
    repeat: false,
    flags: [],
    at: .milliseconds(500)
  )
  #expect(up.forwardsInput)
}

@Test func `service remap disruption clears accepted hold and drops the old release`() throws {
  var input = try fixture()
  var delivery = Remap.OutputDelivery()
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  let hold = input.session.advance(to: .milliseconds(200))
  try delivery.send(hold) { event in
    try input.submit(event) { _, flags in #expect(flags == physicalControl) }
  }
  #expect(throws: ModifierRemapInput.Failure.self) {
    try input.receive(code: source, type: .flagsChanged, repeat: false, flags: [], at: .milliseconds(220))
  }
  input.reset(held: [source], flags: [])
  try delivery.recover { event in
    try input.submit(event) { edge, flags in
      #expect(edge == .init(keyCode: control.keyCode, phase: .up))
      #expect(flags.isEmpty)
    }
  }
  #expect(!input.logicalControl)
  let oldRelease = try input.receive(code: source, type: .keyUp, repeat: false, flags: [], at: .milliseconds(230))
  #expect(oldRelease == .init(forwardsInput: false))
}

@Test func `service remap disruption leaves unrelated keys forwarded`() throws {
  var input = try fixture()
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  input.reset(held: [], flags: [])

  let down = try input.receive(
    code: UInt16(kVK_ANSI_A),
    type: .keyDown,
    repeat: false,
    flags: [],
    at: .milliseconds(10)
  )
  let up = try input.receive(code: UInt16(kVK_ANSI_A), type: .keyUp, repeat: false, flags: [], at: .milliseconds(20))
  #expect(down.forwardsInput)
  #expect(up.forwardsInput)
}

@MainActor
@Test func `shared keyboard route matches early control A exactly once`() throws {
  var input = try fixture()
  var delivery = Remap.OutputDelivery()
  let signature = KeyboardActivation.syntheticSignature
  let router = MachPortSystem.EventRouter(syntheticSignature: signature)
  let letter = UInt16(kVK_ANSI_A)
  let matcher = KeyboardTriggers.Matcher(rules: [
    .init(workflowID: "plain-a", signature: .init(keyCode: letter, flags: 0)),
    .init(workflowID: "control-a", signature: .init(keyCode: letter, flags: CGEventFlags.maskControl.rawValue)),
    .init(workflowID: "escape", signature: .init(keyCode: source, flags: 0)),
  ])
  var offered: [Int64] = []
  var matches: [String] = []
  var submitted: [Remap.Event] = []

  func route(
    _ key: UInt16,
    down: Bool,
    at milliseconds: Int,
    repeat isRepeat: Bool = false,
    tag: Int64 = 0,
    servicePID: Bool = false
  ) throws -> CGEvent? {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
    event.flags = []
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    if !servicePID { event.setIntegerValueField(.eventSourceUnixProcessID, value: 0) }
    return router.route(event, type: event.type) { raw in
      let forwards = KeyboardActivation.route(raw) { raw in
        let decision = input.route(raw, at: .milliseconds(milliseconds), delivery: &delivery) { edge, _ in
          submitted.append(edge)
        }
        #expect(!decision.failed)
        return decision.forwards
      } match: { logical in
        offered.append(logical.keyCode)
        if let signature = KeyboardActivation.signature(for: logical),
           let id = matcher.match(signature, frontmostBundleIdentifier: nil) {
          matches.append(id)
        }
      }
      return forwards ? .passThrough : .suppress
    }
  }

  #expect(try route(source, down: true, at: 0) == nil)
  let routedChord = try route(letter, down: true, at: 30)
  let chord = try #require(routedChord)
  #expect(chord.flags.contains(.maskControl))
  _ = try route(letter, down: true, at: 40, repeat: true)
  _ = try route(letter, down: true, at: 50, tag: signature)
  _ = try route(letter, down: true, at: 60, servicePID: true)
  _ = try route(letter, down: false, at: 70)
  #expect(try route(source, down: false, at: 80) == nil)
  #expect(offered == [Int64(letter)])
  #expect(matches == ["control-a"])
  #expect(submitted == [.init(keyCode: control.keyCode, phase: .down), .init(keyCode: control.keyCode, phase: .up)])
}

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
      holdDuration: .milliseconds(200)
    ))
  }

  func send(
    _ code: UInt16,
    _ phase: ModifierRemapping.Event.Phase,
    _ milliseconds: Int,
    flags: CGEventFlags = [],
    timestamp: UInt64? = nil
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
