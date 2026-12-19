#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import Testing

  @MainActor
  struct KeyboardActivationRecoveryTests {
    private func bind(_ keyboard: KeyboardActivation, to app: NSRunningApplication, ordinary: Bool = false,
                      run: @escaping @MainActor (String, pid_t) async -> Void = { _, _ in Issue.record("Unexpected dispatch") }) throws
    {
      var workflow = ConfigurationDocument.Workflow.nextWindow
      workflow.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: []),
      ], bundleIdentifier: app.bundleIdentifier, leaderKey: true)
      var workflows = [workflow]
      if ordinary {
        var chord = ConfigurationDocument.Workflow.nextWindow
        chord.keyboardActivation = .init(keyCode: 14, modifiers: [.control])
        workflows.append(chord)
      }
      let group = ConfigurationDocument.Group(id: "group", name: "Group", symbol: "", color: "", isEnabled: true, workflows: workflows)
      let file = ConfigurationFile(configurations: [.init(id: "config", name: "Config", groups: [group])], requiresActivationReview: false)
      try keyboard.replace(from: ConfigurationReader.parse(file.encoded()), activeModeID: nil,
                           pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: run)
    }

    private func importedBinding(leader: Bool, ordinary: Bool, bundle: String, folder: URL) async throws -> (ConfigurationDocument, ConfigurationFile.ImportedKeyboardRoute) {
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var file: ConfigurationFile
      if leader {
        let document = try await LegacyKeyboardMigrationTests().sharedLeaderDocument(bundle: bundle, dir: folder)
        file = try #require(document.file)
      } else {
        let draft = try await OriginalRebindingTests().fixture(repeatField: "", output: #"{"key":".","modifiers":["^","~","@"]}"#,
                                                               rule: nil, modifiers: #"["@"]"#, key: "F3", commandMeta: #""notification":"bezel","#)
        file = try #require(draft.document.file)
        try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      }
      if ordinary {
        var chord = ConfigurationDocument.Workflow.nextWindow
        chord.keyboardActivation = .init(keyCode: 14, modifiers: [.control])
        file.configurations[0].groups.append(.init(id: "ordinary", name: "Ordinary", symbol: "", color: "", isEnabled: true, workflows: [chord]))
      }
      file.requiresActivationReview = true
      let document = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded())).document
      let routes = try #require(document.file).approvedImportedKeyboardRoutes(layout: layout)
      let route = try #require(routes[leader ? "leader" : "w"])
      try #require(leader ? route.leaderKey == true : route.dispatchesRepeat == true && route.replacement != nil)
      return (document, route)
    }

    @Test(arguments: [false, true], [false, true])
    func `posting recovery restores imported leaders and repeating replacements`(leader: Bool, ordinary: Bool) async throws {
      let app = RepeatTestApplication()
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: folder) }
      let (document, route) = try await importedBinding(leader: leader, ordinary: ordinary, bundle: app.bundle, folder: folder)
      var posting = true, restores = 0
      var tap: MachPortSystem.EventTap.Context?
      var runs: [String] = []
      let keyboard = KeyboardActivation(frontmost: { app }, canPost: { posting }, hasAccess: { true }, secureInput: { false },
                                        postReplay: { _, _ in Issue.record("Unexpected replay") })
      keyboard.sessionActive = { true }
      keyboard.presentNotification = { _, _ in true }
      keyboard.makeBindingTap = { configuration in
        { signature, handler, disruption in
          .init(configuration: configuration, syntheticSignature: signature, handler: handler, onDisruption: disruption,
                operations: .init(start: { _, _, context in
                  #expect(tap == nil)
                  tap = context
                  return context
                }, stop: { _, _, _ in tap = nil }))
        }
      }
      func install(_ keyboard: KeyboardActivation) {
        keyboard.replace(from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                         run: { id, _ in runs.append(id) }, runMatchedMenu: { _, _ in Issue.record("Unexpected menu dispatch") })
      }
      keyboard.restoreKeyboardBindings = { [weak keyboard] in
        guard let keyboard else { return }

        restores += 1
        install(keyboard)
      }
      defer { keyboard.stop() }
      func edge(_ index: Int, _ type: CGEventType) throws {
        let context = try #require(tap)
        let key = route.keys[index]
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let suppressed = context.deliver(type: type, event: event) == nil
        #expect(suppressed == (posting && leader))
        let expected = posting ? route.replacement?.code ?? key.code : key.code
        #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(expected))
      }
      install(keyboard)
      posting = false
      install(keyboard)
      try edge(0, .keyDown)
      try edge(0, .keyUp)
      #expect(runs.isEmpty)
      if ordinary {
        let context = try #require(tap)
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 14, keyDown: true))
        event.flags = [.maskNonCoalesced, .maskControl]
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(context.deliver(type: .keyDown, event: event) != nil)
        let deadline = ContinuousClock.now + .seconds(2)
        while runs.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(runs.count == 1 && runs == document.file?.keyboardActivations(activeModeID: nil).map(\.workflowID))
        runs.removeAll()
      }
      posting = true
      let deadline = ContinuousClock.now + .seconds(2)
      while restores == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      try #require(restores == 1)
      try edge(0, .keyDown)
      if leader {
        try edge(1, .keyDown)
        try edge(1, .keyUp)
      }
      try edge(0, .keyUp)
      while leader, runs.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      #expect(runs == (leader ? ["leader"] : []))
      posting = false
      install(keyboard)
      keyboard.stop()
      posting = true
      try await Task.sleep(for: .milliseconds(600))
      #expect(tap == nil && restores == 1)
    }

    @Test func `posting recovery restores consuming sequences beside an ordinary binding`() async throws {
      let app = RepeatTestApplication()
      var posting = true, starts = 0, runs = 0
      var tap: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(frontmost: { app }, canPost: { posting }, hasAccess: { true }, secureInput: { false },
                                        postReplay: { _, _ in Issue.record("Unexpected replay") })
      keyboard.sessionActive = { true }
      keyboard.makeBindingTap = { configuration in
        { signature, handler, disruption in
          .init(configuration: configuration, syntheticSignature: signature, handler: handler, onDisruption: disruption,
                operations: .init(start: { _, _, context in
                  #expect(tap == nil)
                  starts += 1
                  tap = context
                  return context
                }, stop: { _, _, _ in tap = nil }))
        }
      }
      func install(_ keyboard: KeyboardActivation) throws {
        try bind(keyboard, to: app, ordinary: true) { _, _ in runs += 1 }
      }
      func expectRuns(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while runs < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(runs == count)
      }
      keyboard.restoreKeyboardBindings = { [weak keyboard] in
        guard let keyboard else { return }

        do { try install(keyboard) } catch { Issue.record(error) }
      }
      defer { keyboard.stop() }
      func consumed(_ code: UInt16, _ type: CGEventType = .keyDown) throws -> Bool {
        let context = try #require(tap)
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
        event.flags = code == 13 ? .maskNonCoalesced : [.maskNonCoalesced, .maskControl]
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        return context.deliver(type: type, event: event) == nil
      }
      try install(keyboard)
      posting = false
      try install(keyboard)
      #expect(try !consumed(12))
      #expect(try !consumed(14))
      try await expectRuns(1)
      posting = true
      let deadline = ContinuousClock.now + .seconds(2)
      while starts < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      try #require(starts == 3)
      #expect(try consumed(12))
      #expect(try consumed(12, .keyUp))
      #expect(try consumed(13))
      #expect(try consumed(13, .keyUp))
      try await expectRuns(2)
      posting = false
      try install(keyboard)
      keyboard.stop()
      posting = true
      try await Task.sleep(for: .milliseconds(600))
      #expect(tap == nil && starts == 4)
    }

    @Test func `expired leader replays once before the remapper consumes the next press`() async throws {
      let app = RepeatTestApplication()
      var tap: MachPortSystem.EventTap.Context?
      var events: [String] = []
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
        .init(syntheticSignature: signature, handler: handler, onDisruption: disruption,
              operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
      }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false }, postReplay: { event, pid in
        #expect(pid == app.processIdentifier && event.getIntegerValueField(.keyboardEventKeycode) == 12)
        events.append(event.type == .keyDown ? "down" : "up")
      })
      var now = ContinuousClock.now
      keyboard.sequenceNow = { now }
      try keyboard.startRemapping(remap: { event in
        if event.keyCode == 13 {
          events.append("remap")
          return false
        }
        return true
      }, onDisruption: { _ in })
      defer { keyboard.stop(); keyboard.stopRemapping() }
      try bind(keyboard, to: app)
      let context = try #require(tap)
      func send(_ code: UInt16, _ type: CGEventType) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
        event.flags = code == 12 ? [.maskNonCoalesced, .maskControl] : .maskNonCoalesced
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(context.deliver(type: type, event: event) == nil)
      }
      try send(12, .keyDown)
      try send(12, .keyUp)
      now += .milliseconds(750)
      try send(13, .keyDown)
      #expect(events == ["down", "up", "remap"])
      try await Task.sleep(for: .milliseconds(800))
      #expect(events == ["down", "up", "remap"])
    }

    @Test func `standalone tap recovery waits for safety and stops with bindings`() async throws {
      let app = RepeatTestApplication()
      var taps: [MachPortSystem.EventTap.Context] = []
      var secure = false, active = true, access = true, posting = false
      let keyboard = KeyboardActivation(frontmost: { app }, canPost: { posting }, hasAccess: { access }, secureInput: { secure })
      keyboard.sessionActive = { active }
      keyboard.makeBindingTap = { configuration in
        { signature, handler, disruption in
          .init(configuration: configuration, syntheticSignature: signature, handler: handler, onDisruption: disruption,
                operations: .init(start: { _, _, context in taps.append(context); return context }, stop: { _, _, _ in }))
        }
      }
      keyboard.restoreKeyboardBindings = { [weak keyboard] in
        guard let keyboard else { return }

        do { try bind(keyboard, to: app) } catch { Issue.record(error) }
      }
      defer { keyboard.stop() }
      func waitForStart(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while taps.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(taps.count == count)
      }
      try bind(keyboard, to: app)
      #expect(taps.isEmpty)
      posting = true
      try await waitForStart(1)
      let original = try #require(taps.first)
      active = false
      original.onDisruption(.timeout)
      try await Task.sleep(for: .milliseconds(600))
      #expect(taps.count == 1)
      active = true
      access = false
      try await Task.sleep(for: .milliseconds(600))
      #expect(taps.count == 1)
      access = true
      secure = true
      try await Task.sleep(for: .milliseconds(600))
      #expect(taps.count == 1)
      secure = false
      try await waitForStart(2)
      original.onDisruption(.timeout)
      taps[1].onDisruption(.userInput)
      keyboard.stop()
      try await Task.sleep(for: .milliseconds(600))
      #expect(taps.count == 2)
    }
  }
#endif
