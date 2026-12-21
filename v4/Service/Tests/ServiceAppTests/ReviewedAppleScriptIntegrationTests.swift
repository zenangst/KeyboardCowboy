#if DEBUG
  import AppKit
  import Configuration
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  @MainActor
  struct ReviewedAppleScriptIntegrationTests {
    @Test(arguments: ["scoped", "excluded", "guarded"])
    func `keyboard script requires exact current independent consent before consuming`(scope: String) async throws {
      let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      defer { try? FileManager.default.removeItem(at: home) }
      let apps = NSWorkspace.shared
        .runningApplications
        .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
      let app = try #require(apps.first)
      let bundle = try #require(app.bundleIdentifier)
      let other = try #require(apps.first { $0.bundleIdentifier != bundle })
      let excluded = try #require(other.bundleIdentifier)
      let (document, review) = try await prepareReview(
        scope: scope, home: home, location: location, bundle: bundle, excluded: excluded,
      )
      let state = DispatchState(app: app, review: review, location: location)
      try await state.verify(document, other: other, scope: scope, excluded: excluded)
    }

    private func prepareReview(
      scope: String, home: URL, location: ConfigurationLocation, bundle: String, excluded: String,
    ) async throws -> (ConfigurationDocument, InlineShellApproval.Review) {
      let global = scope != "scoped"
      let rule = global ? "" : #""rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"#
      let extra = scope == "excluded" ? #"{"key":"z","modifiers":["fn"]},"# : ""
      let continuation = global ?
        #"""
        ,{"id":"other","name":"Other","rule":{"allowedBundleIdentifiers":["\#(excluded)"]},\#
        "workflows":[{"id":"reserved","name":"Reserved","commands":[],\#
        "trigger":{"keyboardShortcuts":{"holdDuration":0.075,"shortcuts":[{"key":"x","modifiers":["^"]},\#
        \#(extra){"key":"q","modifiers":["fn"]}]}}}]}
        """# :
        ""
      let legacy = home.appending(path: "legacy.json")
      let bytes = #"""
      [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Group",\#(rule)"workflows":[
        {"id":"w","name":"Workflow","execution":"concurrent","commands":[{"scriptCommand":{"kind":{"appleScript":\#
      {"variant":{"regular":{}}}},"source":{"inline":{"_0":"  fixture only\n"}},"meta":{"id":"s","enabled":true,\#
      "name":"Script"}}}],
         "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"q","modifiers":["fn"]}]}}}
      ]}\#(continuation)]}]
      """#
      try Data(bytes.utf8).write(to: legacy)
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      let document = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
      let manual = InlineShellApproval.review(in: document, at: location, workflow: address, commandID: "s")
      #expect(manual == nil)
      let review = try #require(InlineShellApproval.keyboardReview(
        in: document,
        at: location,
        workflow: address,
        commandID: "s",
      ))
      let key = try #require(review.binding?.keys.first)
      #expect(review.isKeyboardAppleScript)
      #expect(review.binding?.bundleIdentifier == (global ? nil : bundle))
      #expect(review.binding?.excludedBundleIdentifiers == (scope == "excluded" ? [excluded] : nil))
      #expect((review.binding?.scopedScriptPrefixes?[excluded] != nil) == (scope == "guarded"))
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      #expect(Int(key.code) == layout.keyCode(for: "q"))
      #expect(key.flags == CGEventFlags([.maskNonCoalesced, .maskSecondaryFn]).rawValue)
      return (document, review)
    }

    @MainActor private final class DispatchState {
      var app: NSRunningApplication
      let review: InlineShellApproval.Review
      let location: ConfigurationLocation
      init(app: NSRunningApplication, review: InlineShellApproval.Review, location: ConfigurationLocation) {
        self.app = app
        self.review = review
        self.location = location
      }

      var dispatches = 0
      var revokeBeforeAppleScript = false
      var completed = false
      func makeRunner() -> ServiceRunner {
        ServiceRunner(frontmostApplication: { [self] in app }, makeScriptDispatcher: { [self] in
          if revokeBeforeAppleScript {
            do { try InlineShellApproval.revoke(review, at: location) } catch { Issue.record(error) }
            return makeDispatcher { _, _ in Issue.record("Revoked source reached the executor"); return nil }
          }
          dispatches += 1
          return makeDispatcher { source, id in
            #expect(source.utf8.elementsEqual("  fixture only\n".utf8))
            #expect(id == "s")
            return nil
          }
        }, openEditor: { Issue.record("Unexpected editor") })
      }

      func makeKeyboard() throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
        var context: MachPortSystem.EventTap.Context?
        let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
          .init(
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disrupted,
            operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }),
          )
        }, frontmost: { [self] in app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
        try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
        return try (keyboard, #require(context))
      }

      func bind(_ keyboard: KeyboardActivation, document: ConfigurationDocument, runner: ServiceRunner) {
        keyboard.replace(
          from: document,
          activeModeID: nil,
          shellLocation: location,
          runShell: { [self] id, pid, token in
            do { #expect(try await runner.run(
              id,
              origin: .keyboardTrigger(processIdentifier: pid),
              keyboardShell: (location, token),
            ) == .succeeded) } catch { Issue.record(error) }
            completed = true
          },
          pressPeek: { _, _ in nil },
          releasePeek: { _, _ in },
          run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
        )
      }

      func verify(
        _ document: ConfigurationDocument, other: NSRunningApplication, scope: String, excluded: String,
      ) async throws {
        let runner = makeRunner()
        runner.loadConfiguration(document)
        defer { runner.stop() }
        let (keyboard, tap) = try makeKeyboard()
        defer { keyboard.stop(); keyboard.stopRemapping() }
        let key = try #require(review.binding?.keys.first)
        func bind() { self.bind(keyboard, document: document, runner: runner) }
        func press(pid: Int64 = 0) throws -> Bool {
          let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
          event.flags = .init(rawValue: key.flags)
          event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
          let consumed = tap.deliver(type: .keyDown, event: event) == nil
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
          #expect((tap.deliver(type: .keyDown, event: event) == nil) == consumed)
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
          event.type = .keyUp
          #expect(tap.deliver(type: .keyUp, event: event) != nil)
          return consumed
        }
        bind()
        #expect(try !press())
        try InlineShellApproval.approve(review, at: location)
        let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
        bind()
        #expect(try !press(pid: 123))
        let target = app
        app = other
        if scope == "guarded" {
          let prefix = try #require(review.binding?.scopedScriptPrefixes?[excluded])
          let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: prefix.code, keyDown: true))
          event.flags = .init(rawValue: prefix.flags)
          event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
          #expect(tap.deliver(type: .keyDown, event: event) != nil)
        }
        #expect(try !press())
        if scope != "guarded" { app = target }
        #expect(try await runner.run("w") == .succeeded)
        #expect(dispatches == 1)
        dispatches = 0
        await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(
          "w",
          keyboardShell: (location, review),
        ) }
        try #require(try press())
        let deadline = ContinuousClock.now + .seconds(2)
        while !completed, ContinuousClock.now < deadline { await Task.yield() }
        #expect(completed && dispatches == 1)
        try await verifyRevocation(runner, document: document, receipt: receipt, bind: bind, press: { try press() })
      }

      func verifyRevocation(
        _ runner: ServiceRunner, document: ConfigurationDocument, receipt: InlineShellApproval.Review,
        bind: () -> Void, press: () throws -> Bool,
      ) async throws {
        revokeBeforeAppleScript = true
        await #expect(throws: ServiceIPC.Failure.keyboardScriptApprovalRequired) {
          try await runner.run(
            "w",
            origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
            keyboardShell: (location, receipt),
          )
        }
        revokeBeforeAppleScript = false
        #expect(try !press())
        await #expect(throws: ServiceIPC.Failure.keyboardScriptApprovalRequired) {
          try await runner.run(
            "w",
            origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
            keyboardShell: (location, receipt),
          )
        }
        try InlineShellApproval.approve(review, at: location)
        #expect(InlineShellApproval.approvedSource(for: receipt, at: location) == nil)
        bind()
        let stale = try #require(String(data: document.source, encoding: .utf8)).replacingOccurrences(
          of: "fixture only",
          with: "changed fixture",
        )
        try Data(stale.utf8).write(to: location.url, options: .atomic)
        #expect(try !press())
        await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
          try await runner.run(
            "w",
            origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
            keyboardShell: (location, receipt),
          )
        }
        bind()
        #expect(try !press())
        #expect(dispatches == 1)
      }
    }
  }
#endif
