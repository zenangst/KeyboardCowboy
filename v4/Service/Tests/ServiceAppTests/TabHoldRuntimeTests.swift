import Carbon
import Foundation
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

struct TabHoldRuntimeTests {
  @MainActor
  @Test func `active workflow hold requires an enabled rule and an enabled shared tap`() {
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
  @Test func `running v3 blocks the configured hold before starting shared tap`() {
    let keyboard = KeyboardActivation()
    let runtime = ModifierRemapRuntime(keyboard: keyboard, isV3Running: { true })
    #expect(runtime.runtimeStatus(requested: false).tabInactiveReason == .remappingOff)
    #expect(runtime.runtimeStatus(requested: true).tabInactiveReason == .notOptedIn)
    #expect(!runtime.isWorkflowHoldActive)
    var rule = ModifierRemapping.Document.WorkflowHold()
    rule.isEnabled = true
    runtime.applyWorkflowHold(rule)
    #expect(!runtime.isWorkflowHoldActive)
    #expect(!runtime.isWorkflowHoldDraining)
    #expect(runtime.workflowHoldStatus.contains("v3"))
    #expect(runtime.runtimeStatus(requested: true) == .init(
      requested: true, tapEnabled: false, tabOptedIn: false, tabInactiveReason: .conflictingRuntime,
    ))
    #expect(!keyboard.isRemapping)
  }

  @Test func `only current frontmost target is eligible`() {
    let frontmost = ModifierRemapRuntime.Target(pid: 42, launchDate: .distantPast)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: nil, eventPID: 42) == nil)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: frontmost, eventPID: 43) == nil)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: frontmost, eventPID: 42) == frontmost)
    #expect(ModifierRemapRuntime.tabEventTarget(frontmost: frontmost, eventPID: 0) == frontmost)
  }
}
