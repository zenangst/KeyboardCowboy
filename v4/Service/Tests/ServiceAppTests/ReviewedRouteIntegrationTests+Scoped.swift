#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyboardTriggers
  import KeyCodeSystem
  @testable import MachPortSystem
  import os
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  extension ReviewedRouteIntegrationTests {
    @Test(arguments: ["q", "u"])
    func `scoped import`(key: String) async throws {
      let apps = NSWorkspace.shared
        .runningApplications
        .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
      let app = try #require(apps.first)
      let other = try #require(apps.first { $0.bundleIdentifier != app.bundleIdentifier })
      let groups = try scopedGroups(app: app, other: other, key: key)
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let source = #"[{"id":"c","name":"Example","groups":[\#(groups.joined(separator: ","))]}]"#
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: url) }
      let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
      var reviewDraft = try #require(pending.file)
      let unreviewed = try #require(reviewDraft.configurations[0].groups.firstIndex { $0.id == "group-unreviewed-tap" })
      // Approving the file must not activate a tap omitted from the reviewed routes.
      reviewDraft.configurations[0].groups[unreviewed].workflows[0].importedKeyboardRoute = nil
      let approved = try await ConfigurationWriter
        .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(reviewDraft)))
        .document
      let review = try #require(approved.file).activationReview()
      #expect(review.runnableWorkflows.contains { $0.id == "button" })
      #expect(review.legacyTriggerWorkflows.contains { $0.id == "button" })
      try await verifyScoped(key: key, first: app, other: other, pending: pending, approved: approved)
    }

    private func scopedGroups(app: NSRunningApplication, other: NSRunningApplication, key: String) throws -> [String] {
      let open = #"""
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder",\#
      "bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},\#
      "meta":{"id":"open","enabled":true,"name":"Open"}}}
      """#
      let shell = #"""
      {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf example"}},"meta":{"id":"script","name":"Script",\#
      "enabled":true}}}
      """#
      let button = #"""
      {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
      "properties":["identifier"],"value":"fixture-button"}],"meta":{"id":"press","name":"Press","enabled":true}}}
      """#
      let text = #"""
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"fixture","mode":"Instant","actions":[],"meta":{"id":"t",\#
      "name":"Text","enabled":true}}}}}}
      """#
      let playback = #"""
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"},{"key":"-",\#
      "modifiers":["$"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Play"}}}
      """#
      let singleOutput = #"""
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"}]}}},\#
      "meta":{"id":"keys","enabled":true,"name":"Tap"}}}
      """#
      let firstBundle = try #require(app.bundleIdentifier)
      return try [
        group("first", bundle: firstBundle, key: key, command: open),
        group("second", bundle: #require(other.bundleIdentifier), key: key, command: open),
        group("shell", bundle: firstBundle, key: "b", command: shell),
        group("button", bundle: firstBundle, key: "v", command: button),
        group("text", bundle: firstBundle, key: "t", command: text),
        group("pairs", bundle: firstBundle, key: "p", command: playback),
        group("edges", bundle: firstBundle, key: "e", command: playback, allowRepeat: nil),
        group(
          "unreviewed-tap",
          bundle: firstBundle,
          key: "a",
          command: singleOutput + "," + menu("File", "Example").replacingOccurrences(
            of: #""enabled":true"#,
            with: #""enabled":false"#,
          ),
        ),
      ]
    }

    private func menu(_ root: String, _ item: String) -> String {
      #"""
      {"menuBarCommand":{"meta":{"id":"menu","name":"Menu","enabled":true},\#
      "tokens":[{"menuItem":{"name":"\#(root)"}},\#
      {"menuItem":{"name":"\#(item)"}}]}}
      """#
    }

    private func group(
      _ id: String, bundle: String, key: String, command: String, allowRepeat: Bool? = false,
    ) -> String {
      let repeatField = allowRepeat.map { #""allowRepeat":\#($0),"# } ?? ""
      return #"""
      {"id":"group-\#(id)","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
      "workflows":[{"id":"\#(id)","name":"Example","commands":[\#(command)],\#
      "trigger":{"keyboardShortcuts":{\#(repeatField)"shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}]}
      """#
    }

    private func scopedKeyboard(
      frontmost: @escaping @MainActor () -> NSRunningApplication,
    ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
      var context: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }),
        )
      }, frontmost: frontmost, canPost: { true }, hasAccess: { true }, secureInput: { false })
      try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
      return try (keyboard, #require(context))
    }

    private func verifyScoped(
      key: String, first: NSRunningApplication, other: NSRunningApplication,
      pending: ConfigurationDocument, approved: ConfigurationDocument,
    ) async throws {
      var app = first
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let (keyboard, tap) = try scopedKeyboard { app }
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var callbacks: [String] = []
      var actions: [String] = []
      let runner = ServiceRunner(frontmostApplication: { app }, recordAction: { action in
        if case let .originalApplication(_, bundle) = action {
          actions.append(bundle)
        } else { Issue.record("Unexpected action") }
      }, openEditor: { Issue.record("Unexpected editor") })
      defer { runner.stop() }
      func bind(_ document: ConfigurationDocument) {
        bindScoped(document, keyboard: keyboard, runner: runner) { callbacks.append($0) }
      }
      func press(_ label: String, expectRepeatPassthrough: Bool = false) throws -> Bool {
        try pressScoped(label, layout: layout, tap: tap, expectRepeatPassthrough: expectRepeatPassthrough)
      }
      bind(pending)
      #expect(try !press(key))
      bind(approved)
      #expect(try !press("b"))
      #expect(try !press("v"))
      #expect(try !press("t"))
      #expect(try !press("p", expectRepeatPassthrough: true))
      #expect(try !press("e", expectRepeatPassthrough: true))
      #expect(try !press("a", expectRepeatPassthrough: true))
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run("unreviewed-tap", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
      }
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

    private func bindScoped(
      _ document: ConfigurationDocument, keyboard: KeyboardActivation, runner: ServiceRunner,
      record: @escaping (String) -> Void,
    ) {
      runner.loadConfiguration(document)
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, pid in
          do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
          } catch { Issue.record(error) }
          record(id)
        },
      )
    }

    private func pressScoped(
      _ label: String, layout: KeyCodeSystem.Layout.ShortcutLookup, tap: MachPortSystem.EventTap.Context,
      expectRepeatPassthrough: Bool,
    ) throws -> Bool {
      let code = try #require(layout.keyCode(for: label))
      let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: true))
      down.flags = [.maskNonCoalesced, .maskSecondaryFn]
      down.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let consumed = tap.deliver(type: .keyDown, event: down) == nil
      if expectRepeatPassthrough {
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: down) != nil)
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      }
      down.type = .keyUp
      let release = tap.deliver(type: .keyUp, event: down)
      if expectRepeatPassthrough { #expect(release != nil) }
      return consumed
    }
  }
#endif
