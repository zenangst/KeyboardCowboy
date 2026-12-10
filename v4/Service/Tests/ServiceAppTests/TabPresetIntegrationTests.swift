#if DEBUG
  import AppKit
  import Carbon
  @testable import MachPortSystem
  import ModifierRemappingFeature
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  @MainActor
  struct TabPresetIntegrationTests {
    @Test(arguments: [false, true])
    func `menu delegate routes tab through shared tap`(existingEscapeRemap: Bool) async throws {
      var contexts: [MachPortSystem.EventTap.Context] = []
      let keyboard = KeyboardActivation { signature, handler, disrupted in
        .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
              operations: .init(start: { _, _, context in
                contexts.append(context)
                return context
              }, stop: { _, _, _ in }))
      }
      let first = MomentaryLayerInput.Target(pid: 42, launchDate: .distantPast)
      let second = MomentaryLayerInput.Target(pid: 43, launchDate: .distantPast)
      var frontmost = first
      var pending: [@MainActor () async -> Void] = []
      var actions: [String] = []
      var posts: [(CGEvent, pid_t)] = []
      var preflights = 0
      var access = true
      var failLaunch = false
      let notifications = NotificationCenter()
      let host = ModifierRemapRuntime.TabHost(
        hasAccess: { access }, secureInput: { false }, keyHeld: { $0 == kVK_Tab }, frontmost: { frontmost },
        notifications: notifications, loadWorkflowHold: { nil }, preflight: { preflights += 1 }, post: { posts.append(($0, $1)) },
        enqueue: { pending.append($0) }, openSpotlight: {
          if failLaunch { throw CocoaError(.fileNoSuchFile) }
          actions.append("Spotlight")
        }, openRex: { actions.append("Rex") },
      )
      let runtime = ModifierRemapRuntime(keyboard: keyboard, tabHost: host, isV3Running: { false })
      defer { runtime.stop() }
      if existingEscapeRemap {
        let rule = try #require(ModifierRemapping.Rule(
          source: .escape, tapKeyCode: UInt16(kVK_Escape), holdModifier: .leftControl, holdDuration: .milliseconds(200),
        ))
        try runtime.replace(with: rule)
      }
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let preferences = ServicePreferences(defaults: defaults)
      let delegate = ServiceDelegate(preferences: preferences, keyboard: keyboard, modifierRemaps: runtime)
      delegate.toggleTabPreset()
      #expect(!runtime.isTabPresetOptedIn)
      #expect(preflights == 0)
      preferences.requestRemappingForLaunch()
      delegate.resumeTabPreset()
      #expect(!ServicePreferences(defaults: defaults).tabPresetEnabled)
      #expect(runtime.runtimeStatus(requested: true).tabInactiveReason == .notOptedIn)
      #expect(contexts.count == (existingEscapeRemap ? 1 : 0))
      delegate.toggleTabPreset()
      #expect(runtime.runtimeStatus(requested: true) == .init(
        requested: true, tapEnabled: true, tabOptedIn: true, tabInactiveReason: nil, tabLastOutcome: .noTabCallback,
      ))
      #expect(preflights == 1)
      try #require(contexts.count == 1)
      let context = contexts[0]

      var outcome: ServiceIPC.Status.Remapping.TabOutcome? { runtime.runtimeStatus(requested: true).tabLastOutcome }
      func forwards(_ key: Int, _ type: CGEventType, flags: CGEventFlags = [], timestamp: UInt64? = nil,
                    pid: Int64? = nil, source: Int64 = 0, signature: Int64 = 0, repeats: Bool = false) throws -> Bool
      {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(key), keyDown: type == .keyDown))
        event.flags = flags
        event.timestamp = timestamp ?? DispatchTime.now().uptimeNanoseconds
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: source)
        event.setIntegerValueField(.eventSourceUserData, value: signature)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: pid ?? Int64(frontmost.pid))
        return context.deliver(type: type, event: event) != nil
      }

      #expect(try forwards(kVK_Tab, .keyDown, signature: KeyboardActivation.syntheticSignature))
      #expect(try forwards(kVK_Tab, .keyDown, source: Int64(ProcessInfo.processInfo.processIdentifier)))
      #expect(outcome == .noTabCallback)
      #expect(try forwards(kVK_Tab, .keyDown, repeats: true))
      #expect(outcome == .noInitialDown)
      #expect(try forwards(kVK_Tab, .keyDown))
      #expect(outcome == .rejectedOwnership)
      #expect(try forwards(kVK_Tab, .keyUp))
      #expect(try forwards(kVK_Tab, .keyDown, timestamp: 0))
      #expect(outcome == .rejectedStale)
      #expect(try forwards(kVK_Tab, .keyUp))
      #expect(try forwards(kVK_Tab, .keyDown, flags: .maskShift))
      #expect(outcome == .rejectedModifiers)
      #expect(try forwards(kVK_Tab, .keyUp))
      #expect(try forwards(kVK_Tab, .keyDown, pid: 99))
      #expect(outcome == .rejectedTarget)
      #expect(try forwards(kVK_Tab, .keyUp))
      access = false
      #expect(try forwards(kVK_Tab, .keyDown))
      #expect(outcome == .rejectedBlocker)
      #expect(try forwards(kVK_Tab, .keyUp))
      access = true

      for key in [kVK_ANSI_D, kVK_ANSI_E] {
        #expect(try !forwards(kVK_Tab, .keyDown))
        #expect(outcome == .claimed)
        #expect(try !forwards(key, .keyDown))
        #expect(outcome == .queued)
        #expect(try !forwards(key, .keyUp))
        #expect(try !forwards(kVK_Tab, .keyUp))
        try #require(pending.count == 1)
        await pending.removeFirst()()
        #expect(outcome == .dispatched)
      }
      #expect(actions == ["Spotlight", "Rex"])
      #expect(posts.isEmpty)

      #expect(try !forwards(kVK_Tab, .keyDown))
      #expect(try !forwards(kVK_Tab, .keyUp))
      #expect(posts.map { $0.0.type } == [.keyDown, .keyUp])
      for (event, pid) in posts {
        #expect(pid == first.pid)
        #expect(event.getIntegerValueField(.keyboardEventKeycode) == kVK_Tab)
        #expect(event.getIntegerValueField(.eventSourceUserData) == KeyboardActivation.syntheticSignature)
      }

      #expect(try !forwards(kVK_Tab, .keyDown))
      frontmost = second
      #expect(try forwards(kVK_ANSI_D, .keyDown))
      #expect(outcome == .cancelled)
      #expect(try forwards(kVK_ANSI_D, .keyUp))
      #expect(try !forwards(kVK_Tab, .keyUp))
      #expect(pending.isEmpty)

      #expect(try !forwards(kVK_Tab, .keyDown))
      #expect(try !forwards(kVK_ANSI_E, .keyDown))
      try #require(pending.count == 1)
      // Even a focus change and return before dispatch invalidates the queued action.
      frontmost = first
      notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
      frontmost = second
      await pending.removeFirst()()
      #expect(outcome == .cancelled)
      #expect(try !forwards(kVK_ANSI_E, .keyUp))
      #expect(try !forwards(kVK_Tab, .keyUp))
      #expect(actions == ["Spotlight", "Rex"])
      #expect(posts.count == 2)
      failLaunch = true
      #expect(try !forwards(kVK_Tab, .keyDown))
      #expect(try !forwards(kVK_ANSI_D, .keyDown))
      #expect(try !forwards(kVK_ANSI_D, .keyUp))
      #expect(try !forwards(kVK_Tab, .keyUp))
      try #require(pending.count == 1)
      await pending.removeFirst()()
      #expect(outcome == .launchFailed)
      delegate.toggleTabPreset()
      #expect(outcome == nil)
      #expect(!runtime.isTabPresetOptedIn)
      #expect(keyboard.isRemappingTapEnabled == existingEscapeRemap)
      #expect(!ServicePreferences(defaults: defaults).tabPresetEnabled)
    }

    @Test func `saved Tab selection respects the global switch and explicit safety recovery`() throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let notifications = NotificationCenter()
      var v3Running = false
      func launch() -> ServiceDelegate {
        let keyboard = KeyboardActivation { signature, handler, disrupted in
          .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
                operations: .init(start: { _, _, context in context }, stop: { _, _, _ in }))
        }
        let host = ModifierRemapRuntime.TabHost(
          hasAccess: { true }, secureInput: { false }, keyHeld: { _ in false }, notifications: notifications, loadWorkflowHold: { nil }, preflight: {},
        )
        let runtime = ModifierRemapRuntime(keyboard: keyboard, tabHost: host, isV3Running: { v3Running })
        let delegate = ServiceDelegate(preferences: ServicePreferences(defaults: defaults), keyboard: keyboard, modifierRemaps: runtime)
        delegate.resumeTabPreset()
        return delegate
      }

      let first = launch()
      first.preferences.setRemappingEnabled(true)
      first.modifierRemaps.setTabPresetOptIn(true) // Previous per-launch consent.
      #expect(!ServicePreferences(defaults: defaults).tabPresetEnabled)
      first.modifierRemaps.stop()

      let second = launch()
      #expect(!second.modifierRemaps.isTabPresetOptedIn)
      second.toggleTabPreset()
      #expect(second.modifierRemaps.isTabPresetOptedIn)
      second.modifierRemaps.stop()

      let third = launch()
      defer { third.modifierRemaps.stop() }
      #expect(third.modifierRemaps.isTabPresetOptedIn)
      #expect(!third.modifierRemaps.isLayerOptedIn)
      v3Running = true
      third.modifierRemaps.checkForV3Launch()
      v3Running = false
      notifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
      #expect(!third.modifierRemaps.isTabPresetOptedIn)
      third.resumeTabPreset()
      #expect(third.modifierRemaps.isTabPresetOptedIn)
      third.toggleModifierRemaps()
      #expect(!third.modifierRemaps.isTabPresetOptedIn)
      #expect(third.preferences.tabPresetEnabled)
      let fourth = launch()
      #expect(!fourth.modifierRemaps.isTabPresetOptedIn)
    }
  }
#endif
