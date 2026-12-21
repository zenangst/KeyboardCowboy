#if DEBUG
  import AppKit
  import Carbon
  import Configuration
  import Foundation
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import Testing

  @MainActor
  struct KeyboardRootReservationTests {
    @Test(arguments: ["'", "g"])
    func `modifier distinct imported roots survive held binding approval`(key: String) async throws {
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let root = try UInt16(#require(layout.keyCode(for: key)))
      let url = try writeReservedRoots(key: key)
      defer { try? FileManager.default.removeItem(at: url) }
      let imported = try await ConfigurationWriter.prepareLegacyImport(from: url).document
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported).document
      let before = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout))
      try #require(Set(before.keys) == ["w0", "w1", "w2", "w3"])
      let document = try await makeKeyboardRootReservationDocument(layout: layout, root: root, approved: approved)
      let held = try makeKeyboardRootReservationHeld(layout: layout, root: root, before: before, document: document)
      let (keyboard, tap) = try rootKeyboard()
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var dispatched: [String] = []
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, _ in dispatched.append(id) },
      )
      try await verifyRootEdges(tap: tap, root: root, held: held, dispatched: { dispatched })
    }

    private func writeReservedRoots(
      key: String,
    ) throws -> URL {
      let app = #"""
      {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder",\#
      "bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},\#
      "meta":{"id":"open","enabled":true,"name":"Open"}}}
      """#
      let groups = [["r~"], ["^"], ["fn"], ["r~", "fn"]].enumerated().map { index, modifier in
        let flags = modifier.map { "\"\($0)\"" }.joined(separator: ",")
        return #"""
        {"id":"g\#(index)","name":"Group","rule":{"allowedBundleIdentifiers":["com.apple.finder"]},\#
        "workflows":[{"id":"w\#(index)","name":"Open","commands":[\#(app)],\#
        "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"\#(key)","modifiers":[\#(flags)]}]}}}]}
        """#
      }
      let data = Data(
        #"""
        [{"id":"c","name":"Test","groups":[{"id":"held","name":"Held","workflows":[]},\#
        \#(groups.joined(separator: ","))]}]
        """#
        .utf8,
      )
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try data.write(to: url)
      return url
    }

    private func makeKeyboardRootReservationDocument(
      layout: KeyCodeSystem.Layout.ShortcutLookup,
      root: UInt16,
      approved: ConfigurationDocument,
    ) async throws -> ConfigurationDocument {
      let edit = try await ConfigurationWriter.prepareEdit(in: approved) { file in
        try file.importHeldKeyBindings(
          source: root,
          bindings: [(1, 83)],
          enabled: true,
          in: ("c", "held"),
          layout: layout,
        )
      }
      return try await ConfigurationWriter.prepareActivationApproval(in: edit.document).document
    }

    private func makeKeyboardRootReservationHeld(
      layout: KeyCodeSystem.Layout.ShortcutLookup,
      root: UInt16,
      before: [String: ConfigurationFile.ImportedKeyboardRoute],
      document: ConfigurationDocument,
    ) throws -> ConfigurationFile.KeyboardSequenceActivation {
      let final = try #require(document.file)
      #expect(final.keyboardSequenceActivations().count == 1)
      #expect(final.approvedImportedKeyboardRoutes(layout: layout) == before)

      let held = try #require(final.keyboardSequenceActivations().first)
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: "c",
        groupID: "held",
        workflowID: held.workflowID,
      )
      var scoped = final
      func optionLeader(_ bundle: String?) -> ConfigurationDocument.Workflow.KeyboardSequenceActivation {
        .init(
          chords: [.init(keyCode: root, modifiers: [.option]), .init(keyCode: 1, modifiers: [])],
          bundleIdentifier: bundle,
          heldLeader: true,
        )
      }
      for scope in [nil, "com.apple.finder"] {
        #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
          try scoped.setKeyboardSequence(at: address, sequence: optionLeader(scope))
        }
      }
      try scoped.setKeyboardSequence(at: address, sequence: optionLeader("org.example.Other"))
      scoped.requiresActivationReview = false
      #expect(scoped.approvedImportedKeyboardRoutes(layout: layout) == before)

      // A mode chord owns its implicit Fn alias even if the mode is not currently selected.
      var mode = final
      mode.configurations[0].groups[0].workflows[0].keyboardSequenceActivation = nil
      mode.configurations[0].groups[0].workflows[0].commands = mode.configurations[0].groups[1].workflows[0].commands
      mode.configurations[0].groups[0].workflows[0].keyboardModeActivation = .init(
        keyCode: root,
        modifiers: [.option],
        bundleIdentifier: "com.apple.finder",
        modeID: "editing",
      )
      #expect(Set(mode.approvedImportedKeyboardRoutes(layout: layout).keys) == ["w1", "w2"])

      #expect(mode.keyboardActivations(activeModeID: "editing").allSatisfy { $0.workflowID != held.workflowID })
      mode.configurations[0].groups[0].workflows[0].keyboardModeActivation = .init(
        keyCode: root,
        modifiers: [.option],
        bundleIdentifier: "org.example.Other",
        modeID: "editing",
      )
      #expect(mode.keyboardActivations(activeModeID: "editing").contains { $0.workflowID == held.workflowID })
      #expect(mode.approvedImportedKeyboardRoutes(layout: layout) == before)
      return held
    }

    private func rootKeyboard() throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
      let target = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
        .first)
      var callback: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(
        makeRemapTap: { signature, handler, disruption in
          .init(
            syntheticSignature: signature,
            handler: handler,
            onDisruption: disruption,
            operations: .init(start: { _, _, context in callback = context; return context }, stop: { _, _, _ in }),
          )
        },
        frontmost: { target },
        canPost: { true },
        hasAccess: { true },
        secureInput: { false },
        postReplay: { _, _ in Issue.record("Unexpected replay") },
      )
      try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
      return try (keyboard, #require(callback))
    }

    private func verifyRootEdges(
      tap: MachPortSystem.EventTap.Context,
      root: UInt16,
      held: ConfigurationFile.KeyboardSequenceActivation,
      dispatched: () -> [String],
    ) async throws {
      func consumed(
        _ code: UInt16,
        _ type: CGEventType,
        flags: CGEventFlags = [],
        repeat repeated: Bool = false,
      ) throws -> Bool {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
        event.flags = flags.union(.maskNonCoalesced)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        return tap.deliver(type: type, event: event) == nil
      }
      func waitFor(_ count: Int) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while dispatched().count < count, ContinuousClock.now < deadline { await Task.yield() }
        await Task.yield()
      }
      let rightOption: CGEventFlags = [.maskAlternate, CGEventFlags(rawValue: UInt64(NX_DEVICERALTKEYMASK))]
      let control: CGEventFlags = [.maskControl, CGEventFlags(rawValue: UInt64(NX_DEVICELCTLKEYMASK))]
      for (index, flags) in [rightOption, control, .maskSecondaryFn].enumerated() {
        #expect(try consumed(root, .keyDown, flags: flags))
        #expect(try consumed(root, .keyDown, flags: flags, repeat: true))
        #expect(try !consumed(root, .keyUp))
        await waitFor(index + 1)
      }
      #expect(try consumed(root, .keyDown))
      #expect(try consumed(root, .keyDown, flags: rightOption, repeat: true))
      #expect(try consumed(1, .keyDown))
      #expect(try consumed(1, .keyDown, repeat: true))
      #expect(try consumed(root, .keyUp, flags: control))
      #expect(try consumed(1, .keyUp))
      await waitFor(5)
      #expect(dispatched() == ["w0", "w1", "w2", held.workflowID, held.workflowID])
    }
  }
#endif
