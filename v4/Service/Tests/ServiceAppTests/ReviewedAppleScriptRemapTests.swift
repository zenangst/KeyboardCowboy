#if DEBUG
  import AppKit
  import Carbon
  @testable import MachPortSystem
  import ModifierRemappingFeature
  import ScriptingFeature
  @testable import ServiceApp
  import Testing

  extension HeldDesktopTests {
    @Test func `reviewed inline AppleScript delays the remap callback and the injected tap recovers`() async throws {
      let input = try DesktopInput()
      let keyboard = input.makeKeyboard()
      let runtime = input.makeRuntime(keyboard)
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: url) }
      defer { keyboard.stop(); runtime.stop() }
      var rule = ModifierRemapping.Document.WorkflowHold()
      rule.isEnabled = true
      try JSONEncoder().encode(ModifierRemapping.Document(workflowHold: rule)).write(to: url)
      runtime.enable(from: url)
      let start = ContinuousClock.now
      while input.context == nil, start.duration(to: .now) < .seconds(3) {
        try await Task.sleep(for: .milliseconds(10))
      }
      let tap = try #require(input.context)
      let baseline = ContinuousClock.now
      let idle = try await Task { @MainActor in
        let delivered = ContinuousClock.now
        try input.probeRemap(tap)
        return baseline.duration(to: delivered)
      }.value
      let (occupied, delay) = try await input.measureReviewedScript(tap)
      let interrupted = ContinuousClock.now
      try #require(!keyboard.isRemappingTapEnabled)
      while input.context === tap, interrupted.duration(to: .now) < .seconds(3) {
        try await Task.sleep(for: .milliseconds(10))
      }
      let recovered = try #require(input.context)
      try #require(recovered !== tap && keyboard.isRemappingTapEnabled)
      let recovery = interrupted.duration(to: .now)
      try input.probeRemap(recovered)
      print("Reviewed AppleScript: idle=\(idle), occupied=\(occupied),",
            "callback=\(delay), recovery=\(recovery)")
    }
  }

  private extension HeldDesktopTests.DesktopInput {
    func measureReviewedScript(_ tap: MachPortSystem.EventTap.Context) async throws -> (Duration, Duration) {
      // Pure computation: no Apple events to other applications or saved script sources.
      let dispatcher = ScriptCommandDispatcher(.production)
      var probe: Task<ContinuousClock.Instant, Error>?
      let submitted = ContinuousClock.now
      let output = try await dispatcher.executeReviewedAppleScript(id: "isolated-counter") {
        probe = Task { @MainActor in
          let delivered = ContinuousClock.now
          // Model a missed callback deadline, not the system's actual timeout threshold.
          if submitted.duration(to: delivered) > .milliseconds(5) {
            let event = try #require(CGEvent(source: nil))
            _ = tap.deliver(type: .tapDisabledByTimeout, event: event)
          } else {
            try self.probeRemap(tap)
          }
          return delivered
        }
        return """
        set n to 0
        repeat 300000 times
          set n to n + 1
        end repeat
        return n as text
        """
      }
      let returned = ContinuousClock.now
      #expect(output == "300000")
      let callback = try #require(probe)
      let delivered = try await callback.value
      #expect(delivered >= returned)
      return (submitted.duration(to: returned), submitted.duration(to: delivered))
    }

    func probeRemap(_ tap: MachPortSystem.EventTap.Context) throws {
      #expect(try edge(tap, kVK_Tab, true) == nil)
      for down in [true, false] {
        #expect(try edge(tap, kVK_ANSI_D, down)?.flags.contains(.maskSecondaryFn) == true)
      }
      #expect(try edge(tap, kVK_Tab, false)?.type == .flagsChanged)
    }
  }
#endif
