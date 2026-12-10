import Carbon
import ModifierRemappingFeature
import Testing

private typealias Remap = ModifierRemapping
private let quote = UInt16(kVK_ANSI_Quote)
private let threshold = Duration.milliseconds(200)
private func binding(_ source: Int, _ target: Int) -> Remap.MomentaryLayer.Binding {
  .init(sourceKeyCode: UInt16(source), targetKeyCode: UInt16(target))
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
