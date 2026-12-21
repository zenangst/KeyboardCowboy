#if DEBUG
  import AppKit
  import Carbon
  import Commands
  @testable import Configuration
  import KeyboardTriggers
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import Testing

  @MainActor
  struct GitHubSlashOwnershipTests {
    @Test func `standalone slash leader and fn space owned slash use their exact routes`() async throws {
      let app = try #require(NSWorkspace.shared
        .runningApplications
        .first {
          $0.bundleIdentifier != nil && $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid()
        })
      let bundle = try #require(app.bundleIdentifier)
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: folder) }
      let (layout, approved) = try await makeGitHubSlashOwnershipLayoutApproved(
        bundle: bundle,
        folder: folder,
      )
      let (shared, standalone) = try reviewSlashOwnership(approved: approved, layout: layout, bundle: bundle)
      var tap: MachPortSystem.EventTap.Context?
      var replay: [CGEventType] = []
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
        )
      }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false }, postReplay: { event, pid in
        #expect(pid == app.processIdentifier && event.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_Slash)
        replay.append(event.type)
      })
      try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
      defer { keyboard.stop(); keyboard.stopRemapping() }
      let context = try #require(tap)
      var executions: [String] = []
      let runner = ServiceRunner(frontmostApplication: { app }, openOriginalDestination: { command in
        executions.append(command.path)
      }, openEditor: { Issue.record("Unexpected editor") })
      runner.loadConfiguration(approved)
      defer { runner.stop() }
      try await verifyGitHubSlashOwnership(
        approved: approved,
        standalone: standalone,
        keyboard: keyboard,
        runner: runner,
      )
      try await verifySlashEvents(
        context: context,
        shared: shared,
        standalone: standalone,
        replay: { replay },
        executions: { executions },
      )
    }

    private func makeGitHubSlashOwnershipLayoutApproved(
      bundle: String,
      folder: URL,
    ) async throws -> (KeyCodeSystem.Layout.ShortcutLookup, ConfigurationDocument) {
      let open = #"""
      {"openCommand":{"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}
      """#
      let source = #"""
      [{"id":"c","name":"Config","groups":[{"id":"shared","name":"Shared","workflows":[
        {"id":"shared","name":"Folder","commands":[{"openCommand":{"path":"\#(folder.path)","meta":{"id":"folder",\#
      "name":"Folder","enabled":true}}}],
         "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"f"},{"key":"a"}]}}},
        {"id":"blocked","name":"Reserved","commands":[{"futureCommand":{}}],
         "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"/"},{"key":"g"}]}}}]},
        {"id":"github","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]},\#
      "workflows":[
        {"id":"dashboard","name":"Dashboard","commands":[{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
      "keyboardShortcuts":[{"key":"h","modifiers":["$","@"]}]}}},"meta":{"id":"keys","enabled":true,\#
      "name":"Playback"}}}],
         "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"h"}]}}},
        {"id":"base","name":"Leader","commands":[\#(open)],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "leaderKey":true,"shortcuts":[{"key":"/"},{"key":"g"}]}}}]},
        {"id":"override","name":"Override","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[
        {"id":"standalone","name":"Override","commands":[\#(open)],\#
      "trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "holdDuration":0.08,"shortcuts":[{"key":"/"},{"key":"g"}]}}}]}]}]
      """#
      let url = folder.appending(path: "fixture.json")
      try Data(source.utf8).write(to: url)

      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
      let edit = try await ConfigurationWriter.prepareEdit(in: draft) {
        try $0.importOriginalKeyboardTriggers(in: "shared", layout: layout)
        try $0.importOriginalKeyboardTriggers(in: "github", layout: layout)
        // The scoped Dashboard marker must already own the incoming prefix.
        try $0.importOriginalKeyboardTriggers(in: "github", layout: layout)
        try $0.importOriginalKeyboardTriggers(in: "override", layout: layout)
      }
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document).document
      return (layout, approved)
    }

    private func verifyGitHubSlashOwnership(
      approved: ConfigurationDocument,
      standalone _: ConfigurationFile.ImportedKeyboardRoute,
      keyboard: KeyboardActivation,
      runner: ServiceRunner,
    ) async throws {
      keyboard.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, pid in
          #expect(id == "standalone")
          do {
            #expect(try await runner
              .run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
          } catch { Issue.record(error) }
        },
      )
    }

    private func reviewSlashOwnership(
      approved: ConfigurationDocument,
      layout: KeyCodeSystem.Layout.ShortcutLookup,
      bundle: String,
    ) throws -> (ConfigurationFile.ImportedKeyboardRoute, ConfigurationFile.ImportedKeyboardRoute) {
      let file = try #require(approved.file)
      let routes = file.approvedImportedKeyboardRoutes(layout: layout)
      #expect(Set(routes.keys) == ["shared", "standalone", "base", "dashboard"])
      #expect(routes["base"]?.allowedBundles == ["org.example.Other"])
      let shared = try #require(routes["dashboard"])
      let standalone = try #require(routes["standalone"])
      #expect(standalone.leaderKey == true && standalone.allowedBundles == [bundle])
      #expect(shared.keys.first?.signature.keyCode == UInt16(kVK_Space))
      #expect(standalone.prefixHoldMilliseconds == nil)
      #expect(standalone.requiredSharedPrecedingKey == shared.keys.first)

      // A newly available destination in one app must not disarm a reviewed leader in another.
      var pending = file
      pending.configurations[0].groups[2].workflows[0].importedKeyboardRoute = nil
      let partial = pending.approvedImportedKeyboardRoutes(layout: layout)
      #expect(partial["standalone"] == nil)
      #expect(partial["base"] == routes["base"])
      #expect(partial["base"]?.matchesScope(bundle) == false)
      #expect(partial["dashboard"] == shared)

      return (shared, standalone)
    }

    private func verifySlashEvents(
      context: MachPortSystem.EventTap.Context,
      shared: ConfigurationFile.ImportedKeyboardRoute,
      standalone: ConfigurationFile.ImportedKeyboardRoute,
      replay: () -> [CGEventType],
      executions: () -> [String],
    ) async throws {
      func send(_ key: ConfigurationFile.ImportedKeyboardRoute.Key, _ type: CGEventType) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = CGEventFlags(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.type = type
        #expect(context.deliver(type: type, event: event) == nil)
      }

      let slash = standalone.keys[0], leaf = standalone.keys[1]
      try send(slash, .keyDown)
      try send(slash, .keyUp)
      #expect(replay() == [.keyDown, .keyUp])
      for key in [shared.keys[0], slash, leaf] {
        try send(key, .keyDown)
        try send(key, .keyUp)
      }
      #expect(executions().isEmpty)
      try send(slash, .keyDown)
      try send(leaf, .keyDown)
      try send(leaf, .keyUp)
      try send(slash, .keyUp)
      let deadline = ContinuousClock.now + .seconds(1)
      while executions().isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(executions() == ["https://example.invalid"])
      #expect(replay() == [.keyDown, .keyUp])
    }
  }
#endif
