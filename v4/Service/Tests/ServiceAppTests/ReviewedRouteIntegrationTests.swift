#if DEBUG
  import AppKit
  import Configuration
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import Testing

  @MainActor
  struct ReviewedRouteIntegrationTests {
    @Test(arguments: ["q", "u"])
    func `scoped import`(key: String) async throws {
      let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
      var app = try #require(apps.first)
      let other = try #require(apps.first { $0.bundleIdentifier != app.bundleIdentifier })
      let open = #"{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"open","enabled":true,"name":"Open"}}}"#
      let shell = #"{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf example"}},"meta":{"id":"script","name":"Script","enabled":true}}}"#
      func group(_ id: String, bundle: String, key: String, command: String) -> String {
        #"{"id":"group-\#(id)","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[{"id":"\#(id)","name":"Example","commands":[\#(command)],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}]}"#
      }
      let firstBundle = try #require(app.bundleIdentifier)
      let groups = try [
        group("first", bundle: firstBundle, key: key, command: open),
        group("second", bundle: #require(other.bundleIdentifier), key: key, command: open),
        group("shell", bundle: firstBundle, key: "b", command: shell),
      ]
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let source = #"[{"id":"c","name":"Example","groups":[\#(groups.joined(separator: ","))]}]"#
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: url) }
      let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var context: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
        .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
              operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }))
      }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
      try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
      defer { keyboard.stop(); keyboard.stopRemapping() }
      let tap = try #require(context)
      var callbacks: [String] = []
      var actions: [String] = []
      let runner = ServiceRunner(frontmostApplication: { app }, recordAction: { action in
        if case let .originalApplication(_, bundle) = action { actions.append(bundle) }
        else { Issue.record("Unexpected action") }
      }, openEditor: { Issue.record("Unexpected editor") })
      defer { runner.stop() }
      func bind(_ document: ConfigurationDocument) {
        runner.loadConfiguration(document)
        keyboard.replace(from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: { id, pid in
          do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
          catch { Issue.record(error) }
          callbacks.append(id)
        })
      }
      func press(_ label: String) throws -> Bool {
        let code = try #require(layout.keyCode(for: label))
        let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: true))
        down.flags = [.maskNonCoalesced, .maskSecondaryFn]
        down.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let consumed = tap.deliver(type: .keyDown, event: down) == nil
        down.type = .keyUp
        _ = tap.deliver(type: .keyUp, event: down)
        return consumed
      }
      bind(pending)
      #expect(try !press(key))
      bind(approved)
      #expect(try !press("b"))
      for (index, target) in [app, other].enumerated() {
        app = target
        let consumed = try press(key)
        try #require(consumed)
        let deadline = ContinuousClock.now + .seconds(2)
        while callbacks.count <= index, ContinuousClock.now < deadline { await Task.yield() }
        try #require(callbacks.count == index + 1)
      }
      var edited = try #require(approved.file)
      edited.configurations[0].groups[1].workflows[0].isEnabled = false
      try bind(ConfigurationReader.parse(JSONEncoder().encode(edited)))
      #expect(try !press(key))
      edited.configurations[0].groups[1].workflows.removeAll()
      try bind(ConfigurationReader.parse(JSONEncoder().encode(edited)))
      #expect(try !press(key))
      #expect(callbacks == ["first", "second"])
      #expect(actions == ["com.apple.finder", "com.apple.finder"])
    }
  }
#endif
