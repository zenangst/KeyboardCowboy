import Carbon
import Foundation
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

struct TabHoldRuntimeTests {
  @MainActor
  @Test func `active Tab requires both launch opt-in and an enabled shared tap`() {
    for optedIn in [false, true] {
      for tapEnabled in [false, true] {
        let status = ModifierRemapRuntime.runtimeStatus(requested: true, tapEnabled: tapEnabled, optedIn: optedIn,
                                                        draining: false, inactiveReason: .notOptedIn)
        #expect(status.tabOptedIn == optedIn)
        #expect(status.tapEnabled == tapEnabled)
        #expect(status.tabInactiveReason == (!optedIn ? .notOptedIn : tapEnabled ? nil : .tapUnavailable))
      }
    }
  }

  @MainActor
  @Test func `running v3 blocks Tab preset before starting shared tap`() {
    let keyboard = KeyboardActivation()
    let runtime = ModifierRemapRuntime(keyboard: keyboard, isV3Running: { true })
    #expect(runtime.runtimeStatus(requested: false).tabInactiveReason == .remappingOff)
    #expect(runtime.runtimeStatus(requested: true).tabInactiveReason == .notOptedIn)
    #expect(!runtime.isTabPresetOptedIn)
    runtime.setTabPresetOptIn(true)
    #expect(!runtime.isTabPresetOptedIn)
    #expect(!runtime.isTabPresetDraining)
    #expect(runtime.tabPresetStatus.contains("v3"))
    #expect(runtime.runtimeStatus(requested: true) == .init(
      requested: true, tapEnabled: false, tabOptedIn: false, tabInactiveReason: .conflictingRuntime,
    ))
    #expect(!keyboard.isRemapping)
  }

  @Test func `only current frontmost target is eligible`() {
    let frontmost = MomentaryLayerInput.Target(pid: 42, launchDate: .distantPast)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: nil, eventPID: 42) == nil)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: frontmost, eventPID: 43) == nil)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: frontmost, eventPID: 42) == frontmost)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: frontmost, eventPID: 0) == frontmost)
  }

  @Test func `focus switch after a claim keeps the owned release but drops effects`() {
    let first = MomentaryLayerInput.Target(pid: 42, launchDate: .distantPast)
    let second = MomentaryLayerInput.Target(pid: 42, launchDate: .distantFuture)
    var original: MomentaryLayerInput.Target?
    var input = TabHoldInput()
    func route(_ key: Int, _ phase: ModifierRemapping.Event.Phase, to target: MomentaryLayerInput.Target?) -> TabHoldInput.Decision {
      ModifierRemapRuntime.routeTab(.init(keyCode: UInt16(key), phase: phase), at: .zero, flags: [],
                                    input: &input, original: &original, eligibleTarget: target)
    }

    #expect(route(kVK_Tab, .down, to: nil).forwardsInput)
    #expect(route(kVK_Tab, .up, to: first).forwardsInput)
    #expect(!route(kVK_Tab, .down, to: first).forwardsInput)
    #expect(original == first)
    #expect(route(kVK_ANSI_D, .down, to: second) == .init(forwardsInput: true))
    #expect(route(kVK_Tab, .up, to: first) == .init(forwardsInput: false))
    #expect(original == nil)
    #expect(!input.awaitsSuppressedRelease)
  }
}
