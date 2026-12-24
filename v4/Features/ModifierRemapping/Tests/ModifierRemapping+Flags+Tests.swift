import Carbon
import CoreGraphics
import IOKit.hidsystem
import ModifierRemappingFeature
import Testing

private typealias Modifier = ModifierRemapping.Modifier

@Test(arguments: Modifier.allCases.filter { $0 != .function })
private func `ordinary modifier flag transitions round trip`(side: Modifier) throws {
  let untouched: CGEventFlags = [.maskAlphaShift, .maskSecondaryFn, .maskNonCoalesced]
  let down = try #require(side.replacingPressedState(in: untouched, with: true))
  #expect(down.isSuperset(of: untouched) && down != untouched)
  #expect(Modifier.transition(keyCode: side.keyCode, flags: down)?.phase == .down)
  let up = try #require(side.replacingPressedState(in: down, with: false))
  #expect(up == untouched)
  #expect(Modifier.transition(keyCode: side.keyCode, flags: up)?.phase == .up)
}

@Test func `releasing left control while right control remains held keeps aggregate and right side`() {
  let left = CGEventFlags(rawValue: UInt64(NX_DEVICELCTLKEYMASK))
  let right = CGEventFlags(rawValue: UInt64(NX_DEVICERCTLKEYMASK))
  let both: CGEventFlags = [.maskControl, left, right, .maskShift]
  let rightOnly: CGEventFlags = [.maskControl, right, .maskShift]
  #expect(Modifier.leftControl.replacingPressedState(in: both, with: false) == rightOnly)
  #expect(Modifier.transition(keyCode: Modifier.leftControl.keyCode, flags: rightOnly)?.phase == .up)
  #expect(Modifier.transition(keyCode: Modifier.rightControl.keyCode, flags: rightOnly)?.phase == .down)
}

@Test func `ambiguous flags and special modifier key codes are not decoded`() {
  let left = CGEventFlags(rawValue: UInt64(NX_DEVICELCTLKEYMASK))
  for flags: CGEventFlags in [.maskControl, left] {
    #expect(Modifier.transition(keyCode: Modifier.leftControl.keyCode, flags: flags) == nil)
    #expect(Modifier.leftControl.replacingPressedState(in: flags, with: false) == nil)
  }
  #expect(Modifier.transition(keyCode: UInt16(kVK_CapsLock), flags: .maskAlphaShift) == nil)
  #expect(Modifier.transition(keyCode: UInt16(kVK_Function), flags: .maskSecondaryFn) == nil)
}
