#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  @MainActor final class ShellFixture {
    let document: ConfigurationDocument
    let location: ConfigurationLocation
    let manual, review, globalReview, otherReview: InlineShellApproval.Review
    let commandFlags: UInt64
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    let globalAddress = ConfigurationWriter.WorkflowAddress(
      configurationID: "c",
      groupID: "global",
      workflowID: "global",
    )
    var dispatches = 0
    @MainActor final class Input {
      var foreground: NSRunningApplication?
      var addedFlags: CGEventFlags = []
    }

    let input = Input()
    var context: MachPortSystem.EventTap.Context?
    var completed: [String] = []
    var canRun = true
    init(document: ConfigurationDocument, location: ConfigurationLocation, bundle: String) throws {
      self.document = document
      self.location = location
      manual = try #require(InlineShellApproval.review(
        in: document,
        at: location,
        workflow: address,
        commandID: "s",
      ))
      review = try #require(InlineShellApproval.keyboardReview(
        in: document,
        at: location,
        workflow: address,
        commandID: "s",
      ))
      let key = try #require(review.binding?.keys.first)
      globalReview = try #require(InlineShellApproval.keyboardReview(
        in: document,
        at: location,
        workflow: globalAddress,
        commandID: "s",
      ))
      #expect(Set(globalReview.binding?.excludedBundleIdentifiers ?? []) == [bundle, "example.additional"])
      #expect(Set(review.binding?.allowedBundles ?? []) == [bundle, "example.additional"])
      let otherAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "second")
      otherReview = try #require(InlineShellApproval.keyboardReview(
        in: document,
        at: location,
        workflow: otherAddress,
        commandID: "s",
      ))
      commandFlags = try #require(otherReview.binding?.keys.first?.flags)
      var conflict = try #require(document.file)
      conflict.configurations[0].groups[0].workflows[1].keyboardActivation = .init(
        keyCode: key.code,
        modifiers: [.function],
      )
      let blocked = try ConfigurationReader.parse(JSONEncoder().encode(conflict))
      #expect(InlineShellApproval.keyboardReview(in: blocked, at: location, workflow: address, commandID: "s") == nil)
    }

    lazy var runner = ServiceRunner(frontmostApplication: { [input] in input.foreground },
                                    makeScriptDispatcher: { [unowned self] in
                                      dispatches += 1
                                      return ServiceInlineShellTests.shellDispatcher { source in
                                        #expect(source.utf8.elementsEqual("  fixture only\n".utf8))
                                        return nil
                                      } legacyDirect: { source in
                                        #expect(source == "/fixture/tool --direction west")
                                        return nil
                                      }
                                    }, openEditor: { Issue.record("Unexpected editor") })
    lazy var keyboard = KeyboardActivation(makeRemapTap: { [unowned self] signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { [unowned self] _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }),
      )
    }, frontmost: { [input] in input.foreground }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    func exercise(
      app: NSRunningApplication,
      otherApp: NSRunningApplication,
      otherBundle: String,
      inherited: Bool,
    ) async throws {
      input.foreground = app
      runner.loadConfiguration(document)
      defer { runner.stop() }
      try keyboard.startRemapping(remap: { [input] event in
        event.event.flags.formUnion(input.addedFlags)
        return true
      }, onDisruption: { _ in })
      defer { keyboard.stop(); keyboard.stopRemapping() }
      _ = try #require(context)
      let receipt = try approveRoutes(otherBundle: otherBundle)
      let prefix = try await verifyGlobal(otherApp: otherApp)
      try await verifyScoped(app: app, receipt: receipt)
      try await verifyPair(prefix: prefix)
      try await verifySequences(inherited: inherited)
      try await verifyBurstAndDisable()
    }

    enum Stroke { case single, held, repeatOnly }
    func press(
      code: UInt16? = nil, flags: UInt64? = nil, pid: Int64 = 0, stroke: Stroke = .single,
      ownsUp: Bool = false,
    ) throws -> Bool {
      let tap = try #require(context)
      let key = try #require(review.binding?.keys.first)
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code ?? key.code, keyDown: true))
      event.flags = .init(rawValue: flags ?? key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: stroke == .repeatOnly ? 1 : 0)
      let consumed = tap.deliver(type: .keyDown, event: event) == nil
      if stroke == .held {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      }
      event.type = .keyUp
      #expect((tap.deliver(type: .keyUp, event: event) == nil) == ownsUp)
      return consumed
    }

    func bind(_ snapshot: ConfigurationDocument? = nil) {
      let saved = snapshot ?? document
      runner.loadConfiguration(saved)
      keyboard.replace(
        from: saved,
        activeModeID: nil,
        shellLocation: location,
        canRunShell: { [unowned self] in canRun },
        runShell: { [unowned self] id, pid, token in
          do { #expect(try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: pid),
            keyboardShell: (location, token),
          ) == .succeeded) } catch { Issue.record(error) }
          completed.append(id)
        },
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
      )
    }
  }

  private extension ShellFixture {
    func approveRoutes(otherBundle: String) throws -> InlineShellApproval.Review {
      try InlineShellApproval.approve(manual, at: location)
      bind()
      #expect(try !press())
      try InlineShellApproval.revoke(manual, at: location)
      // A previously unguardable scoped sequence excluded the entire app from the grant.
      var restricted = try #require(document.file)
      let timed = try #require(restricted.configurations[0].groups[2].workflows[0].trigger)
      restricted.configurations[0].groups[2].workflows[0].trigger = .init(timed.source.replacingOccurrences(
        of: "holdDuration",
        with: "unknownTiming",
      ))
      let prior = try ConfigurationReader.parse(JSONEncoder().encode(restricted))
      try prior.source.write(to: location.url, options: .atomic)
      let narrow = try #require(InlineShellApproval.keyboardReview(
        in: prior,
        at: location,
        workflow: globalAddress,
        commandID: "s",
      ))
      #expect(narrow.binding?.matchesScope(otherBundle) == false)
      try InlineShellApproval.approve(narrow, at: location)
      try document.source.write(to: location.url, options: .atomic)
      let retained = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["global"])
      #expect(retained.binding == narrow.binding)
      #expect(InlineShellApproval.approvedSource(for: globalReview, at: location) == nil)
      try InlineShellApproval.approve(globalReview, at: location)
      bind()
      #expect(try !press())
      #expect(try !press(flags: commandFlags))
      try InlineShellApproval.approve(review, at: location)
      try InlineShellApproval.approve(otherReview, at: location)
      let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
      bind()
      return receipt
    }

    func verifyGlobal(otherApp: NSRunningApplication) async throws -> UInt16 {
      input.foreground = otherApp
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let prefix = try #require(layout.keyCode(for: "a").flatMap(UInt16.init(exactly:)))
      #expect(try !press(code: prefix))
      #expect(try !press())
      input.addedFlags = .maskSecondaryFn
      #expect(try !press(code: prefix, flags: CGEventFlags.maskNonCoalesced.rawValue))
      input.addedFlags = []
      #expect(try !press())
      canRun = false
      #expect(try !press())
      canRun = true
      try #require(try press(stroke: .held))
      let globalDeadline = ContinuousClock.now + .seconds(2)
      while completed.isEmpty, ContinuousClock.now < globalDeadline { await Task.yield() }
      #expect(completed == ["global"])
      return prefix
    }

    func verifyScoped(app: NSRunningApplication, receipt: InlineShellApproval.Review) async throws {
      input.foreground = app
      let globalReceipt = try #require(InlineShellApproval
        .approvedKeyboardReviews(in: document, at: location)["global"])
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run(
          "global",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          keyboardShell: (location, globalReceipt),
        )
      }
      #expect(try !press(pid: 123))
      #expect(try !press(stroke: .repeatOnly))
      await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) { try await runner.run(
        "w",
        cliLocation: location,
      ) }
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(
        "w",
        keyboardShell: (location, review),
      ) }
      try #require(try press())
      let deadline = ContinuousClock.now + .seconds(2)
      while completed.count < 2, ContinuousClock.now < deadline { await Task.yield() }
      #expect(completed == ["global", "w"] && dispatches == 2)
      input.addedFlags = .maskSecondaryFn
      try #require(try press(flags: commandFlags & ~CGEventFlags.maskSecondaryFn.rawValue))
      input.addedFlags = []
      let commandDeadline = ContinuousClock.now + .seconds(2)
      while completed.count < 3, ContinuousClock.now < commandDeadline { await Task.yield() }
      #expect(completed == ["global", "w", "second"] && dispatches == 3)
      try InlineShellApproval.revoke(review, at: location)
      #expect(Set(InlineShellApproval.approvedKeyboardReviews(in: document, at: location).keys) == ["global", "second"])
      #expect(try !press())
      await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
        try await runner.run(
          "w",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          keyboardShell: (location, receipt),
        )
      }
      try InlineShellApproval.approve(review, at: location)
      #expect(InlineShellApproval.approvedSource(for: receipt, at: location) == nil)
      bind()
    }

    func verifyPair(prefix: UInt16) async throws {
      let pairAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "global", workflowID: "pair")
      let pairReview = try #require(InlineShellApproval.keyboardReview(
        in: document,
        at: location,
        workflow: pairAddress,
        commandID: "s",
      ))
      let path = try #require(pairReview.binding?.keys)
      try #require(path.count == 2)
      let root = path[0].code, leaf = path[1].code
      #expect(try !press(code: root))
      #expect(try !press(code: leaf))
      try InlineShellApproval.approve(pairReview, at: location)
      bind()
      #expect(try !press(code: prefix))
      #expect(try !press(code: root))
      #expect(try !press(code: leaf))
      #expect(try press(code: root, ownsUp: true))
      #expect(try !press(code: leaf, pid: 42))
      #expect(try !press(code: leaf))
      #expect(try press(code: root, ownsUp: true))
      #expect(try press(ownsUp: true))
      #expect(try press(code: root, ownsUp: true))
      #expect(completed.count == 3 && dispatches == 3)
      #expect(try press(code: leaf, ownsUp: true))
      let pairDeadline = ContinuousClock.now + .seconds(2)
      while completed.count < 4, ContinuousClock.now < pairDeadline { await Task.yield() }
      #expect(completed == ["global", "w", "second", "pair"] && dispatches == 4)
      #expect(try press(code: root, ownsUp: true))
      try InlineShellApproval.revoke(pairReview, at: location)
      #expect(try !press(code: leaf))
    }

    func verifySequences(inherited: Bool) async throws {
      for id in ["move", "resize", "triple"] {
        let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "global", workflowID: id)
        let token = try #require(InlineShellApproval.keyboardReview(
          in: document,
          at: location,
          workflow: address,
          commandID: "s",
        ))
        let keys = try #require(token.binding?.keys)
        try InlineShellApproval.approve(token, at: location)
        bind()
        if keys.count == 3 {
          #expect(token.binding?.claimsSharedPrefix == true && token.binding?.dispatchesRepeat == nil)
          if inherited {
            try verifyExplicitRepeat(token, id: id)
          }
          #expect(try press(code: keys[0].code, flags: keys[0].flags, ownsUp: true))
          #expect(try press(code: keys[1].code, flags: keys[1].flags, ownsUp: true))
          try InlineShellApproval.revoke(token, at: location)
          #expect(try press(code: keys[2].code, flags: keys[2].flags, ownsUp: true))
          #expect(dispatches == 6)
          try InlineShellApproval.approve(token, at: location)
          bind()
        }
        input.addedFlags = .maskSecondaryFn
        if id == "move" { input.addedFlags = try #require(ModifierRemapInput.control.replacingPressedState(
          in: .maskSecondaryFn,
          with: true,
        )) }
        let physical = keys[0].flags & ~input.addedFlags.rawValue
        #expect(try !press(code: keys[0].code, flags: physical, pid: 42))
        let before = completed.count
        #expect(try press(code: keys[0].code, flags: physical, ownsUp: keys.count > 1))
        input.addedFlags = []
        for stroke in keys.dropFirst() {
          #expect(completed.count == before)
          #expect(try press(
            code: stroke.code, flags: stroke.flags, stroke: keys.count == 3 ? .held : .single, ownsUp: true,
          ))
        }
        let limit = ContinuousClock.now + .seconds(2)
        while completed.count == before, ContinuousClock.now < limit { await Task.yield() }
        #expect(completed.last == id && dispatches == before + 1)
      }
    }

    func verifyExplicitRepeat(_ token: InlineShellApproval.Review, id: String) throws {
      let tripleAddress = ConfigurationWriter.WorkflowAddress(
        configurationID: "c",
        groupID: "global",
        workflowID: "triple",
      )
      var changed = try #require(document.file)
      let trigger = try #require(changed.workflow(at: tripleAddress).trigger)
      try changed.editWorkflow(at: tripleAddress) {
        $0.trigger = .init(trigger.source.replacingOccurrences(
          of: #""shortcuts""#,
          with: #""allowRepeat":false,"shortcuts""#,
        ))
      }
      let edited = try ConfigurationReader.parse(JSONEncoder().encode(changed))
      let changedReview = try #require(InlineShellApproval.keyboardReview(
        in: edited,
        at: location,
        workflow: tripleAddress,
        commandID: "s",
      ))
      #expect(changedReview.binding == token.binding)
      try edited.source.write(to: location.url, options: .atomic)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location)[id] == nil)
      try document.source.write(to: location.url, options: .atomic)
      bind()
    }

    func verifyBurstAndDisable() async throws {
      input.addedFlags = CGEventFlags(rawValue: commandFlags)
      #expect(try !press())
      input.addedFlags = .maskSecondaryFn
      let before = completed.count
      for index in 0 ..< 6 {
        #expect(try press(flags: commandFlags & ~CGEventFlags.maskSecondaryFn.rawValue, stroke: .held))
        #expect(keyboard.directPresses?.queued == index)
      }
      await keyboard.pending?.value
      #expect(completed.dropFirst(before).elementsEqual(Array(repeating: "second", count: 6)))
      input.addedFlags = []
      bind()
      var disabled = try #require(document.file)
      disabled.configurations[0].groups[0].workflows[0].isEnabled = false
      let disabledBytes = try JSONEncoder().encode(disabled)
      try disabledBytes.write(to: location.url, options: .atomic)
      #expect(try !press())
      let disabledDocument = try ConfigurationReader.parse(disabledBytes)
      #expect(InlineShellApproval
        .keyboardReview(in: disabledDocument, at: location, workflow: address, commandID: "s") == nil)
      let surviving = InlineShellApproval.approvedKeyboardReviews(in: disabledDocument, at: location)
      #expect(surviving["w"] == nil && surviving["second"] != nil)
      bind(disabledDocument)
      #expect(try !press())
      #expect(dispatches == before + 6)
    }
  }
#endif
