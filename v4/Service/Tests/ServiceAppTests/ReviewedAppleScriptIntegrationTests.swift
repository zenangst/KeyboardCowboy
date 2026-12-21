#if DEBUG
  import AppKit
  import Commands
  import Configuration
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import ServiceIPC
  import Testing
  import WorkflowRuntime

  @MainActor
  struct ReviewedAppleScriptIntegrationTests {
    enum Change: CaseIterable {
      case reload, focus, host, grant, secure, access, reloadAndReenable

      var failure: ServiceIPC.Failure {
        switch self {
        case .reload, .reloadAndReenable: .staleConfiguration
        case .focus, .secure, .access: .workflowFailed
        case .host: .appleScriptHostApprovalRequired
        case .grant: .keyboardScriptApprovalRequired
        }
      }
    }

    @Test(arguments: Change.allCases, [false, true])
    func `reviewed handoff rejects stale input and late replies`(change: Change, submitted: Bool) async throws {
      let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      defer { try? FileManager.default.removeItem(at: home) }
      let app = try injectedKeyboardTarget()
      let (document, review) = try await prepareReview(
        scope: "scoped", home: home, location: location, bundle: #require(app.bundleIdentifier), excluded: "",
      )
      try InlineShellApproval.approve(review, at: location)
      let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
      let probe = Handoff()
      let runner = probe.runner(app: app, submitted: submitted)
      defer { runner.stop() }
      try probe.prepare(change, runner: runner, document: document, review: review, location: location)
      await #expect(throws: change.failure) {
        try await runner.run(
          "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier), keyboardShell: (location, receipt),
        )
      }
      #expect(probe.submissions == (submitted ? 1 : 0))
    }

    @Test(arguments: Change.allCases, [false, true])
    func `compiled handoff never retries or continues a stale workflow`(change: Change, submitted: Bool) async throws {
      let app = try injectedKeyboardTarget()
      let fixture = try await MixedScriptTests.Fixture(keyboardBundle: #require(app.bundleIdentifier))
      try Data("FasdUAS inert".utf8).write(to: fixture.home.appending(path: "fixture.scpt"))
      let review = try #require(InlineShellApproval.keyboardReview(
        in: fixture.document, at: fixture.location,
        workflow: .init(configurationID: "config", groupID: "scripts", workflowID: "compiled"), commandID: "file",
      ))
      try InlineShellApproval.approve(review, at: fixture.location)
      let reviews = InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location)
      let approval = try ApprovedInlineShell(
        review: #require(reviews["compiled"]), location: fixture.location, revision: fixture.document.source,
      )
      let probe = Handoff()
      let runner = probe.runner(app: app, submitted: submitted)
      defer { runner.stop() }
      try probe.prepare(change, runner: runner, document: fixture.document, review: review, location: fixture.location)
      let script = Command.Script(
        kind: .appleScript(variant: .regular), source: .path(fixture.home.appending(path: "fixture.scpt").path),
        meta: .init(id: "file", name: "Compiled"),
      )
      let url = try #require(URL(string: "https://example.invalid/"))
      let steps: [WorkflowRuntime.Step<ServiceRunner.Action>] = [
        .init(metadata: script.meta, payload: .appleScript(script, approval: approval)),
        .init(metadata: .init(id: "tail", name: "Tail"), payload: .openDestination(url, applicationBundleID: nil)),
      ]
      let saved = try ServiceRunner.SavedRun(
        session: #require(runner.workflowSession), revision: runner.configurationRevision,
      )
      await #expect(throws: change.failure) {
        try await runner.execute(
          steps, id: "compiled", lane: .serial, origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          savedRun: saved, inlineShellApprovals: [approval],
        )
      }
      #expect(probe.submissions == (submitted ? 1 : 0))
    }

    @MainActor private final class Handoff {
      var lostFocus = false
      var access = true
      var consent = true
      var secure = false
      var submissions = 0
      var change: () -> Void = {}

      func prepare(
        _ event: Change, runner: ServiceRunner, document: ConfigurationDocument,
        review: InlineShellApproval.Review, location: ConfigurationLocation,
      ) throws {
        runner.loadConfiguration(document)
        let replacement = try ConfigurationReader.parse(document.source + Data(" ".utf8))
        change = { [weak self, weak runner] in
          guard let self, let runner else { return }

          switch event {
          case .reload: runner.loadConfiguration(replacement)
          case .reloadAndReenable:
            consent = false
            runner.loadConfiguration(replacement)
            runner.loadConfiguration(document)
            consent = true
          case .focus: lostFocus = true
          case .host: consent = false
          case .grant:
            do { try InlineShellApproval.revoke(review, at: location) } catch { Issue.record(error) }
          case .secure: secure = true
          case .access: access = false
          }
        }
      }

      func runner(app: NSRunningApplication, submitted: Bool) -> ServiceRunner {
        ServiceRunner(
          frontmostApplication: { [self] in lostFocus ? nil : app }, hasAccessibility: { [self] in access },
          appleScriptConsent: { [self] in consent },
          makeScriptDispatcher: { [self] in
            if !submitted { change() }
            var routes = MixedScriptTests.fakeRoutes()
            routes.appleScriptInline = { [self] _, _ in await reply() }
            routes.reviewedAppleScriptFile = { [self] _ in await reply() }
            return .init(routes: routes)
          },
          secureInput: { [self] in secure },
          openSavedDestination: { _, _ in Issue.record("Stale workflow tail"); return false },
          openEditor: {},
        )
      }

      func reply() async -> String {
        submissions += 1
        await Task.yield()
        change()
        return "late"
      }
    }
  }

  extension ReviewedAppleScriptIntegrationTests {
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
        ServiceRunner(
          frontmostApplication: { [self] in app }, hasAccessibility: { true },
          makeScriptDispatcher: { [self] in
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
          }, secureInput: { false }, openEditor: { Issue.record("Unexpected editor") },
        )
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

      func bind(
        _ keyboard: KeyboardActivation, document: ConfigurationDocument, runner: ServiceRunner, approved: Bool = true,
      ) {
        keyboard.replace(
          from: document,
          activeModeID: nil,
          shellLocation: location,
          allowAppleScript: approved,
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
        self.bind(keyboard, document: document, runner: runner, approved: false)
        #expect(try !press())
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
