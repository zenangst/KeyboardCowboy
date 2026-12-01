import Carbon
import CoreGraphics
import IOKit.hidsystem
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
  _ = input.session.updateRule(try #require(rule))
  return input
}

@Test func serviceOnlyAcceptsTheEnabledEscapeControlRule() {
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

@Test func serviceRemapSuppressesEscapeAndProducesOneTapPair() throws {
  var input = try fixture()
  let down = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  #expect(down == .init(forwardsInput: false))
  let up = try input.receive(code: source, type: .keyUp, repeat: false, flags: [], at: .milliseconds(30))
  #expect(up == .init(output: [.init(keyCode: source, phase: .down), .init(keyCode: source, phase: .up)],
                      forwardsInput: false))
}

@Test func serviceRemapProjectsEarlyChordAndDisablingDropsStaleEscapeRelease() throws {
  var input = try fixture()
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  let chord = try input.receive(code: UInt16(kVK_ANSI_A), type: .keyDown, repeat: false,
                                flags: [.maskShift], at: .milliseconds(30))
  #expect(chord.output == [.init(keyCode: control.keyCode, phase: .down)])
  #expect(chord.forwardsInput)
  let pressed = physicalControl.union(.maskShift)
  for event in chord.output { try input.submit(event) { _, flags in #expect(flags == pressed) } }
  #expect(input.forwardedFlags == pressed)
  for event in input.session.updateRule(nil) {
    try input.submit(event) { _, flags in #expect(flags == .maskShift) }
  }
  #expect(!input.logicalControl)
  let staleUp = try input.receive(code: source, type: .keyUp, repeat: false, flags: [], at: .milliseconds(80))
  #expect(staleUp == .init(forwardsInput: false))
}

@Test func serviceRemapTransfersControlToAnOverlappingPhysicalPress() throws {
  var input = try fixture()
  _ = try input.receive(code: source, type: .keyDown, repeat: false, flags: [], at: .zero)
  for event in input.session.advance(to: .milliseconds(200)) {
    try input.submit(event) { _, flags in #expect(flags == physicalControl) }
  }
  let down = try input.receive(code: control.keyCode, type: .flagsChanged, repeat: false,
                               flags: physicalControl, at: .milliseconds(300))
  #expect(!down.forwardsInput)
  let release = try input.receive(code: source, type: .keyUp, repeat: false, flags: physicalControl,
                                  at: .milliseconds(400))
  for event in release.output {
    try input.submit(event) { _, _ in Issue.record("Do not post a release while physical Control is held") }
  }
  #expect(!input.logicalControl)
  let up = try input.receive(code: control.keyCode, type: .flagsChanged, repeat: false,
                             flags: [], at: .milliseconds(500))
  #expect(up.forwardsInput)
}

@Test func serviceRemapDisruptionClearsAcceptedHoldAndDropsTheOldRelease() throws {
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
