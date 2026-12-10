import Carbon
@testable import ServiceApp
import Testing

@Test func `reviewed original binding preserves V 3 edges and side flags`() {
  var route = KeyboardActivation.OriginalBinding(id: "open", code: 5, bundle: "com.example.Source")
  // A v3 KeyShortcut's complete event signature: non-coalesced, four modifiers, all left.
  let flags = CGEventFlags(rawValue: 0x001E_012B)
  #expect(route.matches(code: 5, flags: flags, bundleID: route.bundle))
  #expect(!route.matches(code: 5, flags: flags, bundleID: "com.example.Other"))
  #expect(!route.matches(code: 5, flags: flags.union(.maskSecondaryFn), bundleID: route.bundle))
  #expect(!route.matches(code: 5, flags: flags.union(.maskAlphaShift), bundleID: route.bundle))
  #expect(!route.matches(code: 5, flags: CGEventFlags(rawValue: 0x001E_0132), bundleID: route.bundle))
  #expect(!route.matches(code: 4, flags: flags, bundleID: route.bundle))
  route.matched = true
  #expect(route.suppressRepeat(.keyDown, isRepeat: true))
  #expect(!route.suppressRepeat(.keyUp, isRepeat: false))
  #expect(!route.suppressRepeat(.keyDown, isRepeat: true))
}
