import Carbon
import ModifierRemappingFeature
import Testing

private typealias Remap = ModifierRemapping
private let quote = UInt16(kVK_ANSI_Quote)
private let m = UInt16(kVK_ANSI_M)
private let q = UInt16(kVK_ANSI_Q)
private let w = UInt16(kVK_ANSI_W)
private let keypad9 = UInt16(kVK_ANSI_Keypad9)
private let keypad8 = UInt16(kVK_ANSI_Keypad8)
private let threshold = Duration.milliseconds(200)
private let keypadBindings = [
  binding(kVK_ANSI_Q, kVK_ANSI_Keypad7), binding(kVK_ANSI_W, kVK_ANSI_Keypad8), binding(kVK_ANSI_E, kVK_ANSI_Keypad9),
  binding(kVK_ANSI_A, kVK_ANSI_Keypad4), binding(kVK_ANSI_S, kVK_ANSI_Keypad5), binding(kVK_ANSI_D, kVK_ANSI_Keypad6),
  binding(kVK_ANSI_Z, kVK_ANSI_Keypad1), binding(kVK_ANSI_X, kVK_ANSI_Keypad2), binding(kVK_ANSI_C, kVK_ANSI_Keypad3),
]

private func binding(_ source: Int, _ target: Int) -> Remap.MomentaryLayer.Binding {
  .init(sourceKeyCode: UInt16(source), targetKeyCode: UInt16(target))
}

private func layer(_ bindings: [Remap.MomentaryLayer.Binding] = keypadBindings) throws -> Remap.MomentaryLayer {
  try #require(Remap.MomentaryLayer(sourceKeyCode: quote, holdDuration: threshold, bindings: bindings))
}

private func event(_ keyCode: UInt16, _ phase: Remap.Event.Phase) -> Remap.Event {
  .init(keyCode: keyCode, phase: phase)
}

private let suppressed = Remap.Decision(forwardsInput: false)
private let forwarded = Remap.Decision(forwardsInput: true)

@Test(arguments: [199, 200, 201])
func `momentary layer tap and hold use exact deadline`(milliseconds: Int) throws {
  var session = try Remap.MomentaryLayerSession(layer: layer())
  let start = Duration.seconds(2)
  #expect(session.receive(event(quote, .down), at: start) == suppressed)
  #expect(session.receive(event(quote, .repeated), at: start + .milliseconds(100)) == suppressed)
  let release = session.receive(event(quote, .up), at: start + .milliseconds(milliseconds))
  let tap = Remap.Decision(output: [event(quote, .down), event(quote, .up)], forwardsInput: false)
  #expect(release == (milliseconds < 200 ? tap : suppressed))
  #expect(!session.awaitsSuppressedRelease)
}

@Test func `momentary layer maps fast chords to actual keypad codes`() throws {
  var session = try Remap.MomentaryLayerSession(layer: layer())
  #expect(session.receive(event(quote, .down), at: .zero) == suppressed)
  for (index, binding) in keypadBindings.enumerated() {
    let time = Duration.milliseconds(index * 3 + 1)
    for (offset, phase) in [Remap.Event.Phase.down, .repeated, .up].enumerated() {
      let decision = session.receive(event(binding.sourceKeyCode, phase), at: time + .milliseconds(offset))
      #expect(decision == .init(output: [event(binding.targetKeyCode, phase)], forwardsInput: false))
    }
  }
  #expect(session.receive(event(quote, .up), at: .milliseconds(30)) == suppressed)
  #expect(session.receive(event(q, .down), at: .milliseconds(31)) == forwarded)
  #expect(session.receive(event(q, .up), at: .milliseconds(32)) == forwarded)
}

@Test func `momentary layer keeps both kinds of press paired across activation`() throws {
  var session = try Remap.MomentaryLayerSession(layer: layer([binding(kVK_ANSI_Q, kVK_ANSI_Keypad9),
                                                              binding(kVK_ANSI_W, kVK_ANSI_Keypad8)]))
  #expect(session.receive(event(w, .down), at: .zero) == forwarded)
  #expect(session.receive(event(quote, .down), at: .milliseconds(1)) == suppressed)
  #expect(session.receive(event(w, .repeated), at: .milliseconds(2)) == forwarded)
  #expect(session.receive(event(w, .up), at: .milliseconds(3)) == forwarded)
  #expect(session.receive(event(q, .down), at: .milliseconds(4)) ==
    .init(output: [event(keypad9, .down)], forwardsInput: false))
  #expect(session.receive(event(q, .down), at: .milliseconds(4)) == suppressed)
  #expect(session.receive(event(m, .down), at: .milliseconds(4)) == forwarded)
  #expect(session.receive(event(m, .up), at: .milliseconds(4)) == forwarded)
  #expect(session.receive(event(quote, .up), at: .milliseconds(5)) == suppressed)
  #expect(session.receive(event(w, .down), at: .milliseconds(6)) == forwarded)
  #expect(session.receive(event(q, .repeated), at: .milliseconds(7)) ==
    .init(output: [event(keypad9, .repeated)], forwardsInput: false))
  #expect(session.receive(event(q, .up), at: .milliseconds(8)) ==
    .init(output: [event(keypad9, .up)], forwardsInput: false))
  #expect(session.receive(event(w, .up), at: .milliseconds(9)) == forwarded)
}

@Test func `momentary layer does not share an output with A physical press`() throws {
  var session = try Remap.MomentaryLayerSession(layer: layer([binding(kVK_ANSI_Q, kVK_ANSI_Keypad9)]))
  #expect(session.receive(event(keypad9, .down), at: .zero) == forwarded)
  #expect(session.receive(event(quote, .down), at: .milliseconds(1)) == suppressed)
  #expect(session.receive(event(q, .down), at: .milliseconds(2)) == forwarded)
  #expect(session.receive(event(keypad9, .up), at: .milliseconds(3)) == forwarded)
  #expect(session.receive(event(q, .repeated), at: .milliseconds(4)) == forwarded)
  #expect(session.receive(event(q, .up), at: .milliseconds(5)) == forwarded)
  #expect(session.receive(event(q, .down), at: .milliseconds(6)) ==
    .init(output: [event(keypad9, .down)], forwardsInput: false))
  #expect(session.receive(event(keypad9, .down), at: .milliseconds(7)) == suppressed)
  #expect(session.receive(event(q, .up), at: .milliseconds(8)) ==
    .init(output: [event(keypad9, .up)], forwardsInput: false))
  #expect(session.receive(event(keypad9, .repeated), at: .milliseconds(9)) == suppressed)
  #expect(session.receive(event(keypad9, .up), at: .milliseconds(10)) == suppressed)
  #expect(session.receive(event(quote, .up), at: .milliseconds(11)) == suppressed)
}

@Test(arguments: [false, true])
func `momentary layer cleanup releases outputs and drains physical pairs`(reset: Bool) throws {
  var session = try Remap.MomentaryLayerSession(layer: layer([binding(kVK_ANSI_Q, kVK_ANSI_Keypad9),
                                                              binding(kVK_ANSI_W, kVK_ANSI_Keypad8)]))
  #expect(session.receive(event(quote, .down), at: .zero) == suppressed)
  #expect(session.receive(event(w, .down), at: .milliseconds(1)) ==
    .init(output: [event(keypad8, .down)], forwardsInput: false))
  #expect(session.receive(event(q, .down), at: .milliseconds(2)) ==
    .init(output: [event(keypad9, .down)], forwardsInput: false))
  let cleanup = reset ? session.reset() : session.updateLayer(nil)
  #expect(cleanup == [event(keypad9, .up), event(keypad8, .up)])
  #expect(session.reset().isEmpty)
  #expect(session.awaitsSuppressedRelease)
  for key in [w, quote, q] {
    #expect(session.receive(event(key, .repeated), at: .milliseconds(3)) == suppressed)
    #expect(session.receive(event(key, .up), at: .milliseconds(4)) == suppressed)
  }
  #expect(!session.awaitsSuppressedRelease)
  #expect(session.receive(event(q, .down), at: .milliseconds(5)) == forwarded)
  #expect(session.receive(event(q, .up), at: .milliseconds(6)) == forwarded)
}

@Test func `momentary layer disruption cancels pending tap and requires known free targets`() throws {
  var session = try Remap.MomentaryLayerSession(layer: layer([binding(kVK_ANSI_Q, kVK_ANSI_Keypad9)]))
  #expect(session.receive(event(quote, .down), at: .zero) == suppressed)
  #expect(session.reset().isEmpty)
  #expect(session.receive(event(quote, .up), at: .milliseconds(1)) == suppressed)
  #expect(session.receive(event(quote, .down), at: .milliseconds(2)) == suppressed)
  #expect(session.receive(event(q, .down), at: .milliseconds(3)) == forwarded)
  #expect(session.receive(event(q, .up), at: .milliseconds(4)) == forwarded)
  #expect(session.receive(event(keypad9, .up), at: .milliseconds(5)) == forwarded)
  #expect(session.receive(event(q, .down), at: .milliseconds(6)) ==
    .init(output: [event(keypad9, .down)], forwardsInput: false))
}

@Test func `momentary layer snapshot protects held targets and allows fresh presses after a lost up`() throws {
  var session = try Remap.MomentaryLayerSession(layer: layer([binding(kVK_ANSI_Q, kVK_ANSI_Keypad9),
                                                              binding(kVK_ANSI_W, kVK_ANSI_Keypad8)]))
  #expect(session.receive(event(quote, .down), at: .zero) == suppressed)
  #expect(session.reset(physicallyHeldKeys: [keypad9]).isEmpty)
  #expect(session.receive(event(quote, .down), at: .milliseconds(1)) == suppressed)
  #expect(session.receive(event(q, .down), at: .milliseconds(2)) == forwarded)
  #expect(session.receive(event(w, .down), at: .milliseconds(3)) ==
    .init(output: [event(keypad8, .down)], forwardsInput: false))
  #expect(session.receive(event(w, .up), at: .milliseconds(4)) ==
    .init(output: [event(keypad8, .up)], forwardsInput: false))
  #expect(session.receive(event(q, .up), at: .milliseconds(5)) == forwarded)
  #expect(session.receive(event(quote, .up), at: .milliseconds(6)) == suppressed)
  #expect(!session.awaitsSuppressedRelease)
}

@Test(arguments: [199, 200, 201])
func `unmapped typing rolls tap only before the deadline`(milliseconds: Int) throws {
  var session = try Remap.MomentaryLayerSession(layer: layer([binding(kVK_ANSI_Q, kVK_ANSI_Keypad9)]))
  let rollTime = Duration.milliseconds(milliseconds)
  let tapped = rollTime < threshold
  let tap = Remap.Decision(output: [event(quote, .down), event(quote, .up)], forwardsInput: true)
  #expect(session.receive(event(quote, .down), at: .zero) == suppressed)
  #expect(session.receive(event(m, .down), at: rollTime) == (tapped ? tap : forwarded))
  #expect(session.receive(event(m, .down), at: rollTime) == forwarded)
  #expect(session.receive(event(quote, .down), at: rollTime) == suppressed)
  #expect(session.receive(event(quote, .repeated), at: rollTime) == suppressed)
  #expect(session.receive(event(m, .repeated), at: rollTime) == forwarded)
  #expect(session.receive(event(m, .up), at: rollTime) == forwarded)
  let mappedDown = Remap.Decision(output: [event(keypad9, .down)], forwardsInput: false)
  let mappedUp = Remap.Decision(output: [event(keypad9, .up)], forwardsInput: false)
  #expect(session.receive(event(q, .down), at: rollTime + .milliseconds(1)) == (tapped ? forwarded : mappedDown))
  #expect(session.receive(event(q, .up), at: rollTime + .milliseconds(2)) == (tapped ? forwarded : mappedUp))
  #expect(session.receive(event(quote, .up), at: rollTime + .milliseconds(3)) == suppressed)
  #expect(!session.awaitsSuppressedRelease)
  #expect(session.receive(event(quote, .down), at: rollTime + .milliseconds(4)) == suppressed)
  #expect(session.receive(event(quote, .up), at: rollTime + .milliseconds(5)) ==
    .init(output: tap.output, forwardsInput: false))
}

@Test func `only fresh typing can roll a pending tap`() throws {
  var session = try Remap.MomentaryLayerSession(layer: layer())
  #expect(session.receive(event(m, .down), at: .zero) == forwarded)
  #expect(session.receive(event(quote, .down), at: .milliseconds(1)) == suppressed)
  #expect(session.receive(event(m, .down), at: .milliseconds(2)) == forwarded)
  #expect(session.receive(event(m, .repeated), at: .milliseconds(3)) == forwarded)
  #expect(session.receive(event(quote, .down), at: .milliseconds(4)) == suppressed)
  #expect(session.receive(event(m, .up), at: .milliseconds(5)) == forwarded)
  #expect(session.receive(event(quote, .up), at: threshold + .milliseconds(1)) == suppressed)
}

@Test(arguments: [kVK_Shift, kVK_Command, kVK_CapsLock, kVK_Function])
func `modifier transitions do not resolve a pending tap`(keyCode: Int) throws {
  var session = try Remap.MomentaryLayerSession(layer: layer())
  let modifier = UInt16(keyCode)
  #expect(session.receive(event(quote, .down), at: .zero) == suppressed)
  #expect(session.receive(event(modifier, .down), at: .milliseconds(1)) == forwarded)
  #expect(session.receive(event(modifier, .up), at: .milliseconds(2)) == forwarded)
  #expect(session.receive(event(quote, .up), at: .milliseconds(3)) ==
    .init(output: [event(quote, .down), event(quote, .up)], forwardsInput: false))
}

@Test func `momentary layer rejects invalid and conflicting bindings`() {
  let valid = binding(kVK_ANSI_Q, kVK_ANSI_Keypad9)
  for invalid in [kVK_Shift, kVK_CapsLock, kVK_Function, kVK_VolumeUp, 0x42, Int(UInt16.max)] {
    #expect(Remap.MomentaryLayer(sourceKeyCode: UInt16(invalid), holdDuration: threshold, bindings: [valid]) == nil)
    #expect(Remap.MomentaryLayer(sourceKeyCode: quote, holdDuration: threshold,
                                 bindings: [binding(invalid, kVK_ANSI_Keypad9)]) == nil)
    #expect(Remap.MomentaryLayer(sourceKeyCode: quote, holdDuration: threshold,
                                 bindings: [binding(kVK_ANSI_Q, invalid)]) == nil)
  }
  #expect(Remap.MomentaryLayer(sourceKeyCode: quote, holdDuration: .zero, bindings: [valid]) == nil)
  for invalidBindings in [
    [], [binding(kVK_ANSI_Quote, kVK_ANSI_Keypad9)], [binding(kVK_ANSI_Q, kVK_ANSI_Quote)],
    [binding(kVK_ANSI_Q, kVK_ANSI_Q)], [valid, binding(kVK_ANSI_Q, kVK_ANSI_Keypad8)],
    [valid, binding(kVK_ANSI_W, kVK_ANSI_Keypad9)], [valid, binding(kVK_ANSI_Keypad9, kVK_ANSI_Keypad8)],
  ] {
    #expect(Remap.MomentaryLayer(sourceKeyCode: quote, holdDuration: threshold, bindings: invalidBindings) == nil)
  }
}
