import Carbon
import CoreGraphics
import IOKit.hidsystem
import KeyboardTriggers
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

private typealias Remap = ModifierRemapping

private func multiInput() throws -> MultiModifierRemapInput {
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  let rules = try [
    #require(Remap.Rule(source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
                        holdDuration: .milliseconds(200))),
    #require(Remap.Rule(source: .keyCode(s), tapKeyCode: s, holdModifier: .function,
                        holdDuration: .milliseconds(200))),
  ]
  var input = MultiModifierRemapInput()
  _ = input.install(rules)
  return input
}

@Test func `multi remaps roll pending A into a tap before S`() throws {
  var input = try multiInput()
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  #expect(!input.receive(code: a, type: .keyDown, isRepeat: false, flags: [], at: .zero).forwardsInput)
  let rolled = input.receive(code: s, type: .keyDown, isRepeat: false, flags: [], at: .milliseconds(30))
  #expect(rolled.output == [.init(keyCode: a, phase: .down), .init(keyCode: a, phase: .up)])
  #expect(!input.receive(code: a, type: .keyUp, isRepeat: false, flags: [], at: .milliseconds(40)).forwardsInput)
  #expect(!input.receive(code: s, type: .keyDown, isRepeat: true, flags: [], at: .milliseconds(45)).forwardsInput)
  let tap = input.receive(code: s, type: .keyUp, isRepeat: false, flags: [], at: .milliseconds(50))
  #expect(tap.output == [.init(keyCode: s, phase: .down), .init(keyCode: s, phase: .up)])
  #expect(!tap.forwardsInput)
}

@MainActor
@Test func `runtime observes dual-role rules reloads and disables without installing a tap`() async throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appending(path: "modifier-remaps.json")
  let rule = Remap.Document.DualRoleRule(
    isEnabled: true, sourceKeyCode: UInt16(kVK_ANSI_A), tapKeyCode: UInt16(kVK_ANSI_A),
    holdModifier: .leftControl, holdMilliseconds: 200,
  )
  try JSONEncoder().encode(Remap.Document(dualRoleRules: [rule])).write(to: url)
  let host = ModifierRemapRuntime.Host(hasAccess: { false }, secureInput: { false }, sessionActive: { true })
  let runtime = ModifierRemapRuntime(keyboard: KeyboardActivation(), host: host, isV3Running: { false })
  runtime.enable(from: url)
  for _ in 0 ..< 100 where !runtime.multiInput.isActive {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(runtime.multiInput.session.rules.count == 1)
  #expect(!runtime.keyboard.isRemappingTapEnabled)

  try JSONEncoder().encode(Remap.Document(dualRoleRules: [])).write(to: url)
  for _ in 0 ..< 100 where runtime.multiInput.isActive {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(!runtime.multiInput.isActive)
  runtime.disable()
  #expect(!runtime.isOptedIn)
  #expect(!runtime.multiInput.isActive)
}

@Test func `multi remaps advance deadline deliver left control and function and release`() throws {
  var input = try multiInput()
  var posted: [(Remap.Event, CGEventFlags)] = []
  let a = UInt16(kVK_ANSI_A)
  let s = UInt16(kVK_ANSI_S)
  _ = input.receive(code: a, type: .keyDown, isRepeat: false, flags: [], at: .zero)
  #expect(input.holdDeadlines[a] == .milliseconds(200))
  try input.send(input.advance(to: .milliseconds(200))) { posted.append(($0, $1)) }
  #expect(posted.map(\.0) == [.init(keyCode: Remap.Modifier.leftControl.keyCode, phase: .down)])
  #expect(posted[0].1.contains(.maskControl))
  let controlUp = input.receive(code: a, type: .keyUp, isRepeat: false, flags: [], at: .milliseconds(220))
  try input.send(controlUp.output) { posted.append(($0, $1)) }

  var functionInput = try multiInput()
  _ = functionInput.receive(code: s, type: .keyDown, isRepeat: false, flags: [], at: .zero)
  #expect(functionInput.holdDeadlines[s] == .milliseconds(200))
  try functionInput.send(functionInput.advance(to: .milliseconds(200))) { posted.append(($0, $1)) }
  #expect(posted.last?.0 == .init(keyCode: UInt16(kVK_Function), phase: .down))
  #expect(posted.last?.1.contains(.maskSecondaryFn) == true)
  let shortcutKey = UInt16(kVK_ANSI_C)
  let shortcut = KeyboardTriggers.Matcher(rules: [
    .init(workflowID: "fn-shortcut", signature: .init(
      keyCode: shortcutKey, flags: posted.last!.1.rawValue,
    )),
  ])
  #expect(shortcut.match(.init(keyCode: shortcutKey, flags: posted.last!.1.rawValue),
                         frontmostBundleIdentifier: nil) == "fn-shortcut")
  let functionUp = functionInput.receive(code: s, type: .keyUp, isRepeat: false, flags: [], at: .milliseconds(230))
  try functionInput.send(functionUp.output) { posted.append(($0, $1)) }
  try input.recover { event, flags in posted.append((event, flags)) }
  try functionInput.recover { event, flags in posted.append((event, flags)) }
  #expect(posted.contains { $0.0 == .init(keyCode: Remap.Modifier.leftControl.keyCode, phase: .up) })
  #expect(posted.last?.0 == .init(keyCode: UInt16(kVK_Function), phase: .up))
}

@Test func `multi remap reset drains stale source release and protects physical modifiers`() throws {
  var input = try multiInput()
  let a = UInt16(kVK_ANSI_A)
  _ = input.receive(code: a, type: .keyDown, isRepeat: false, flags: [], at: .zero)
  var posted: [Remap.Event] = []
  try input.send(input.advance(to: .milliseconds(200))) { event, _ in posted.append(event) }
  _ = input.reset()
  try input.recover { event, _ in posted.append(event) }
  let staleUp = input.receive(code: a, type: .keyUp, isRepeat: false, flags: [], at: .milliseconds(250))
  #expect(!staleUp.forwardsInput)
  #expect(!input.awaitsSuppressedRelease)

  let control = Remap.Modifier.leftControl.keyCode
  var physical = MultiModifierRemapInput()
  let rule = try #require(Remap.Rule(
    source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl, holdDuration: .milliseconds(200),
  ))
  _ = physical.install([rule])
  posted.removeAll()
  let physicalControl: CGEventFlags = [.maskControl, .init(rawValue: UInt64(NX_DEVICELCTLKEYMASK))]
  _ = physical.receive(code: a, type: .keyDown, isRepeat: false, flags: physicalControl, at: .zero)
  try physical.send(physical.advance(to: .milliseconds(200))) { event, _ in
    posted.append(event)
  }
  _ = physical.receive(code: a, type: .keyUp, isRepeat: false, flags: physicalControl, at: .milliseconds(220))
  try physical.send(physical.reset()) { event, _ in posted.append(event) }
  try physical.recover { event, _ in posted.append(event) }
  #expect(posted.allSatisfy { $0.keyCode != control })
}

@Test(arguments: [Remap.Modifier.leftControl, .function])
private func `physical modifier pressed after generated hold is never released`(modifier: Remap.Modifier) throws {
  let a = UInt16(kVK_ANSI_A)
  let rule = try #require(Remap.Rule(
    source: .keyCode(a), tapKeyCode: a, holdModifier: modifier, holdDuration: .milliseconds(200),
  ))
  var input = MultiModifierRemapInput()
  _ = input.install([rule])
  var posted: [Remap.Event] = []
  _ = input.receive(code: a, type: .keyDown, isRepeat: false, flags: [], at: .zero)
  try input.send(input.advance(to: .milliseconds(200))) { event, _ in posted.append(event) }
  let physicalFlags: CGEventFlags = modifier == .function
    ? .maskSecondaryFn
    : [.maskControl, .init(rawValue: UInt64(NX_DEVICELCTLKEYMASK))]
  _ = input.receive(code: modifier.keyCode, type: .flagsChanged, isRepeat: false,
                    flags: physicalFlags, at: .milliseconds(210))
  _ = input.reset()
  try input.recover { event, _ in posted.append(event) }
  let staleUp = input.receive(code: a, type: .keyUp, isRepeat: false, flags: physicalFlags, at: .milliseconds(220))
  #expect(!staleUp.forwardsInput)
  #expect(posted == [.init(keyCode: modifier.keyCode, phase: .down)])
}

@Test(arguments: [UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_S)])
func `dual-role taps preserve Command shortcuts`(source: UInt16) throws {
  let rule = try #require(Remap.Rule(
    source: .keyCode(source), tapKeyCode: source, holdModifier: .leftControl, holdDuration: .milliseconds(200),
  ))
  var input = MultiModifierRemapInput()
  _ = input.install([rule])
  _ = input.receive(code: source, type: .keyDown, isRepeat: false, flags: .maskCommand, at: .zero)
  let tap = input.receive(code: source, type: .keyUp, isRepeat: false, flags: .maskCommand, at: .milliseconds(40))
  var outputs: [(Remap.Event, CGEventFlags)] = []
  try input.send(tap.output) { outputs.append(($0, $1)) }
  #expect(outputs.map(\.0) == [
    .init(keyCode: source, phase: .down),
    .init(keyCode: source, phase: .up),
  ])
  #expect(outputs.allSatisfy { $0.1.contains(.maskCommand) })
}

@Test func `shortcut overrides activate only after the source hold and end on release`() throws {
  let a = UInt16(kVK_ANSI_A)
  let h = UInt16(kVK_ANSI_H)
  let override = Remap.Document.DualRoleRule.ShortcutOverride(
    keyCode: h, outputKeyCode: h, modifiers: [.function],
  )
  let rule = try #require(Remap.Rule(
    source: .keyCode(a), tapKeyCode: a, holdModifier: .leftControl,
    holdDuration: .milliseconds(100), shortcutOverrides: [override],
  ))
  var input = MultiModifierRemapInput()
  _ = input.install([rule])
  _ = input.receive(code: a, type: .keyDown, isRepeat: false, flags: [], at: .zero)
  #expect(input.shortcutOverride(for: h) == .none)
  _ = input.advance(to: .milliseconds(99))
  #expect(input.shortcutOverride(for: h) == .none)
  _ = input.advance(to: .milliseconds(100))
  #expect(input.shortcutOverride(for: h) == .matched(override))
  _ = input.receive(code: a, type: .keyUp, isRepeat: false, flags: [], at: .milliseconds(110))
  #expect(input.shortcutOverride(for: h) == .none)
}

@Test func `overlapping held sources do not choose an ambiguous shortcut override`() throws {
  let overrides = [
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_H), outputKeyCode: UInt16(kVK_ANSI_H), modifiers: [.function],
    ),
    Remap.Document.DualRoleRule.ShortcutOverride(
      keyCode: UInt16(kVK_ANSI_H), outputKeyCode: UInt16(kVK_ANSI_J), modifiers: [.function],
    ),
  ]
  let rules = try [
    #require(Remap.Rule(
      source: .keyCode(UInt16(kVK_ANSI_A)), tapKeyCode: UInt16(kVK_ANSI_A), holdModifier: .leftControl,
      holdDuration: .milliseconds(100), shortcutOverrides: [overrides[0]],
    )),
    #require(Remap.Rule(
      source: .keyCode(UInt16(kVK_ANSI_S)), tapKeyCode: UInt16(kVK_ANSI_S), holdModifier: .function,
      holdDuration: .milliseconds(100), shortcutOverrides: [overrides[1]],
    )),
  ]
  var input = MultiModifierRemapInput()
  _ = input.install(rules)
  _ = input.receive(code: UInt16(kVK_ANSI_A), type: .keyDown, isRepeat: false, flags: [], at: .zero)
  _ = input.advance(to: .milliseconds(100))
  _ = input.receive(code: UInt16(kVK_ANSI_S), type: .keyDown, isRepeat: false, flags: [], at: .milliseconds(101))
  _ = input.advance(to: .milliseconds(201))
  #expect(input.shortcutOverride(for: UInt16(kVK_ANSI_H)) == .ambiguous)
}

@Test func `multi remaps never claim escape tab caps lock or physical modifiers`() throws {
  var input = MultiModifierRemapInput()
  let sources = [UInt16(kVK_Escape), UInt16(kVK_Tab), UInt16(kVK_CapsLock), Remap.Modifier.rightControl.keyCode]
  let rules = try sources.map {
    try #require(Remap.Rule(source: .keyCode($0), tapKeyCode: UInt16(kVK_ANSI_A),
                            holdModifier: .leftControl, holdDuration: .milliseconds(200)))
  }
  #expect(input.install(rules).isEmpty)
  #expect(!input.isActive)
}
