import AppKit
import Carbon
import Foundation
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

struct TabHoldRuntimeTests {
  #if DEBUG
    @MainActor
    @Test func `saved remaps recover after secure input and overlapping sleep and session changes`() async throws {
      let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
      var rule = ModifierRemapping.Document.WorkflowHold()
      rule.isEnabled = true
      try JSONEncoder().encode(ModifierRemapping.Document(workflowHold: rule)).write(to: url)
      defer { try? FileManager.default.removeItem(at: url) }
      let fixture = Recovery()
      try await fixture.exercise(url)
    }

    @MainActor private final class Recovery {
      let notifications = NotificationCenter()
      var secure = true
      var unlocked = true
      var access = true
      var starts = 0
      var taps: [MachPortSystem.EventTap.Context] = []
      func exercise(_ url: URL) async throws {
        let keyboard = KeyboardActivation { signature, handler, disruption in
          .init(
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disruption,
            operations: .init(
              start: { [self] _, _, context in starts += 1; taps.append(context); return context },
              stop: { _, _, _ in },
            ),
          )
        }
        let host = ModifierRemapRuntime.Host(
          hasAccess: { [self] in access },
          secureInput: { [self] in secure },
          sessionActive: { [self] in unlocked },
          keyHeld: { _ in false },
          notifications: notifications,
        )
        let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
        defer { runtime.stop() }
        runtime.enable(from: url)
        try await recoverSession(runtime, keyboard: keyboard)
        try await recoverDisruptions(runtime, keyboard: keyboard)
      }

      func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
      }

      func recoverSession(_ runtime: ModifierRemapRuntime, keyboard: KeyboardActivation) async throws {
        try await waitFor { runtime.runtimeStatus(requested: true).tabInactiveReason == .secureInput }
        secure = false
        try await waitFor { runtime.isWorkflowHoldActive }
        notifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        notifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(600))
        #expect(!keyboard.isRemapping)
        unlocked = false
        notifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        try await Task.sleep(for: .milliseconds(600))
        #expect(!keyboard.isRemapping)
        access = false
        unlocked = true
        try await Task.sleep(for: .milliseconds(600))
        #expect(!keyboard.isRemapping)
        access = true
        try await waitFor { runtime.isWorkflowHoldActive }
        secure = true
        notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(!keyboard.isRemapping)
        secure = false
        try await waitFor { runtime.isWorkflowHoldActive }
        #expect(starts == 3)
      }

      func recoverDisruptions(_ runtime: ModifierRemapRuntime, keyboard: KeyboardActivation) async throws {
        var refreshes = 0
        runtime.restoreKeyboardBindings = { refreshes += 1 }
        secure = true
        try #require(taps.last).onDisruption(.timeout)
        try await Task.sleep(for: .milliseconds(600))
        #expect(!keyboard.isRemapping && refreshes == 0)
        secure = false
        try await waitFor { runtime.isWorkflowHoldActive }
        #expect(starts == 4 && refreshes == 1)
        let interruptedTap = try #require(taps.last)
        interruptedTap.onDisruption(.userInput)
        try await waitFor { !runtime.isWorkflowHoldActive }
        secure = true
        try await Task.sleep(for: .milliseconds(600))
        #expect(!keyboard.isRemapping)
        secure = false
        try await waitFor { runtime.isWorkflowHoldActive }
        #expect(starts == 5 && refreshes == 2)
        // A callback retained by a replaced tap must not tear down its successor.
        interruptedTap.onDisruption(.timeout)
        try await Task.sleep(for: .milliseconds(50))
        #expect(runtime.isWorkflowHoldActive && keyboard.isRemapping)
        notifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        access = false
        runtime.disable()
        notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        access = true
        try await Task.sleep(for: .milliseconds(600))
        #expect(!keyboard.isRemapping && starts == 5 && refreshes == 2)
      }
    }
  #endif

  @MainActor
  @Test func `active workflow hold requires an enabled rule and an enabled shared tap`() {
    for optedIn in [false, true] {
      for tapEnabled in [false, true] {
        let status = ModifierRemapRuntime.runtimeStatus(
          requested: true,
          tapEnabled: tapEnabled,
          optedIn: optedIn,
          draining: false,
          inactiveReason: .notOptedIn,
        )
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
