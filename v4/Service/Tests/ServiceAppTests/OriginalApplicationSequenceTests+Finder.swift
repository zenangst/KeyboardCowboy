#if DEBUG
  import AppKit
  import Carbon
  import Commands
  @testable import Configuration
  import KeyboardTriggers
  import KeyCodeSystem
  @testable import MachPortSystem
  import ModifierRemappingFeature
  @testable import ServiceApp
  import Testing

  extension OriginalApplicationSequenceTests {
    @Test(arguments: [false, true], [false, true])
    func `scoped Fn sequence dispatches the exact saved app and modifiers`(tab: Bool, switchSpace: Bool) async throws {
      let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
        .first)
      let other = try #require(NSWorkspace.shared.runningApplications.first {
        $0.bundleIdentifier != nil && $0.bundleIdentifier != finder.bundleIdentifier && $0.launchDate != nil && !$0
          .isTerminated
      })
      let appPath = "/System/Library/CoreServices/Finder.app"
      let modifiers: Set<Command.Application.Modifier> = switchSpace ? [.switchSpace, .waitForAppToLaunch] :
        [.waitForAppToLaunch]
      let (workflowID, url) = try writeFinderSequence(
        appPath: appPath,
        switchSpace: switchSpace,
      )
      defer { try? FileManager.default.removeItem(at: url) }
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let (command, doc) = try await approveApplicationSequence(
        layout: layout,
        modifiers: modifiers,
        url: url,
        switchSpace: switchSpace,
      )
      #expect(doc.file?.approvedImportedKeyboardRoutes(layout: layout)[workflowID]?
        .allowedBundles == ["com.apple.finder"])

      var front = finder
      let (keyboard, tap) = try finderKeyboard(tab: tab, front: { front })
      defer { keyboard.stop(); keyboard.stopRemapping() }

      let expected = command
      var actions = 0
      let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
        guard case let .originalApplicationOpen(saved, false) = action else { Issue.record("Wrong step"); return }

        #expect(saved == expected && saved.application.path == appPath)
        actions += 1
      }, openEditor: { Issue.record("Unexpected editor") })
      defer { runner.stop() }
      runner.loadConfiguration(doc)
      bindFinder(
        doc: doc,
        keyboard: keyboard,
        runner: runner,
        workflowID: workflowID,
        finder: finder,
      )
      try verifyFinderKeys(tap: tap, layout: layout, tab: tab, pair: (other, finder), select: { front = $0 })
      let deadline = ContinuousClock.now + .seconds(1)
      while actions < 1, ContinuousClock.now < deadline { await Task.yield() }
      #expect(actions == 1)
    }

    private func writeFinderSequence(
      appPath: String,
      switchSpace: Bool,
    ) throws -> (String, URL) {
      let archivedAction = switchSpace ? "peek" : "open"
      let workflowID = "saved-open"
      let source = """
      [{"id":"configuration","name":"Test","groups":[
        {"id":"scoped","name":"Scoped","rule":{"allowedBundleIdentifiers":["com.apple.finder"]},"workflows":[
          {"id":"\(workflowID)","name":"Saved open","execution":"serial",
            "commands":[{"applicationCommand":{"action":"\(archivedAction)",
              "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\
      "path":"\(appPath)"},
              "meta":{"id":"app","name":"Saved app","enabled":true},"modifiers":["waitForAppToLaunch","addToStage"]}}],
            "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"p"}]}}}
        ]}
      ]}]
      """
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      return (workflowID, url)
    }

    private func approveApplicationSequence(
      layout: KeyCodeSystem.Layout.ShortcutLookup,
      modifiers: Set<Command.Application.Modifier>,
      url: URL,
      switchSpace: Bool,
    ) async throws -> (Command.Application, ConfigurationDocument) {
      let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
      var file = try #require(draft.file)
      var workflow = file.configurations[0].groups[0].workflows[0]
      let row = try #require(workflow.commands.first)
      guard case var .application(command) = row.content
      else { throw ConfigurationWriter.SaveError.unsupportedApplicationCommand }

      #expect(command.modifiers == [.waitForAppToLaunch])
      #expect((workflow.originalApplicationSequenceOpen == nil) == switchSpace)
      command.action = .open
      command.modifiers = modifiers
      if switchSpace {
        // Simulate the reviewed canonical v4 command while keeping the saved archive.
        workflow.commands[0] = .init(
          id: row.id,
          name: row.name,
          isEnabled: row.isEnabled,
          kind: row.kind,
          content: .application(command),
          legacyPayload: row.legacyPayload,
        )
      }
      #expect(workflow.originalApplicationSequenceOpen == command)
      var changed = workflow
      var dropsOption = command
      dropsOption.modifiers.remove(.waitForAppToLaunch)
      changed.commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: row.isEnabled,
        kind: row.kind,
        content: .application(dropsOption),
        legacyPayload: row.legacyPayload,
      )
      #expect(changed.originalApplicationSequenceOpen == nil)
      file.configurations[0].groups[0].workflows[0] = workflow
      try file.importOriginalKeyboardTriggers(in: "scoped", layout: layout)
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      let localDraft = try ConfigurationReader.parse(JSONEncoder().encode(file))
      let doc = try await ConfigurationWriter.prepareActivationApproval(in: localDraft).document
      return (command, doc)
    }

    private func finderKeyboard(
      tab: Bool,
      front: @escaping @MainActor () -> NSRunningApplication,
    ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
      var callback: MachPortSystem.EventTap.Context?
      var modifier = SystemFunctionInput()
      modifier.rule = tab ? .init() : nil
      let emit: SystemFunctionInput.Emit = { _, _, _, _ in }
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disruption,
          operations: .init(start: { _, _, context in callback = context; return context }, stop: { _, _, _ in }),
        )
      }, frontmost: front, canPost: { true }, hasAccess: { true }, secureInput: { false }, postReplay: { _, _ in
        Issue.record("Unexpected replay")
      })
      try keyboard.startRemapping(remap: { event in
        do { return try modifier.route(event, eligible: true, emit: emit) ?? true } catch {
          Issue.record(error); return false
        }
      }, forwardsContinuation: { modifier.forwardingContinuation }, finishMatch: { event, forwards in
        do { return try modifier.finishMatch(event, forwards: forwards, emit: emit) } catch {
          Issue.record(error); return false
        }
      }, onDisruption: { _ in })
      return try (keyboard, #require(callback))
    }

    private func bindFinder(
      doc: ConfigurationDocument,
      keyboard: KeyboardActivation,
      runner: ServiceRunner,
      workflowID: String,
      finder: NSRunningApplication,
    ) {
      keyboard.replace(
        from: doc,
        activeModeID: nil,
        pressPeek: { _, _ in Issue.record("Unexpected Peek"); return nil },
        releasePeek: { _, _ in },
        run: { id, pid in
          #expect(id == workflowID && pid == finder.processIdentifier)
          do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
          } catch { Issue.record(error) }
        },
      )
    }

    private func verifyFinderKeys(
      tap: MachPortSystem.EventTap.Context,
      layout: KeyCodeSystem.Layout.ShortcutLookup,
      tab: Bool,
      pair: (NSRunningApplication, NSRunningApplication),
      select: (NSRunningApplication) -> Void,
    ) throws {
      let (other, finder) = pair
      var front = finder
      func passes(_ code: Int, _ type: CGEventType, fn: Bool = false) throws -> Bool {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
        event.flags = fn ? [.maskNonCoalesced, .maskSecondaryFn] : .maskNonCoalesced
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(front.processIdentifier))
        return tap.deliver(type: type, event: event) === event
      }
      let root = try #require(layout.keyCode(for: "a"))
      let leaf = try #require(layout.keyCode(for: "p"))
      for target in [other, finder] {
        front = target
        select(target)
        if tab { #expect(try !passes(kVK_Tab, .keyDown)) }
        #expect(try passes(root, .keyDown, fn: !tab) == (target == other))
        _ = try passes(root, .keyUp, fn: !tab)
        if tab { #expect(try passes(kVK_Tab, .keyUp)) }
        #expect(try passes(leaf, .keyDown) == (target == other))
        #expect(try passes(leaf, .keyUp))
      }
    }
  }
#endif
