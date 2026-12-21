#if DEBUG
  import AppKit
  import Carbon
  @testable import Configuration
  import KeyCodeSystem
  @testable import MachPortSystem
  import ModifierRemappingFeature
  @testable import ServiceApp
  import Testing

  @MainActor
  extension HeldDesktopTests {
    @Test(arguments: [false, true])
    func `directional focus routes queue after held Tab action`(crossApp: Bool) async throws {
      let (directions, url) = try writeDirectionalKeys()
      defer { try? FileManager.default.removeItem(at: url) }
      let document = try await approveDirectionalKeys(directions: directions, url: url)
      let input = try DesktopInput()
      let keyboard = input.makeKeyboard()
      let runtime = input.makeRuntime(keyboard)
      var rule = ModifierRemapping.Document.WorkflowHold()
      rule.isEnabled = true
      runtime.applyWorkflowHold(rule)
      let tap = try #require(input.context)
      defer { keyboard.stop(); runtime.stop() }

      var actions: [String] = []
      let runner = ServiceRunner(
        frontmostApplication: { input.app },
        hasAccessibility: { true },
        canPost: { true },
        recordAction: { action in
          guard case let .focus(kind) = action else { Issue.record("Unexpected action"); return }

          actions.append(String(describing: kind))
        },
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(document)
      defer { input.firstCompletion?.resume() }
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, pid in
          do {
            _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
          } catch { Issue.record(error) }
          if actions.count == 1 { await withCheckedContinuation { input.firstCompletion = $0 } }
        },
      )
      try await verifyDirections(input: input, tap: tap, crossApp: crossApp, actions: { actions })
    }

    private func verifyDirections(
      input: DesktopInput, tap: MachPortSystem.EventTap.Context, crossApp: Bool, actions: () -> [String],
    ) async throws {
      #expect(try input.edge(tap, kVK_Tab, true) == nil)
      let oldPID = input.app.processIdentifier
      #expect(try input.edge(tap, kVK_ANSI_H, true) == nil)
      let deadline = ContinuousClock.now + .seconds(4)
      while input.firstCompletion == nil, ContinuousClock.now < deadline { await Task.yield() }
      try #require(input.firstCompletion != nil)
      if crossApp {
        input.notifications.post(
          name: NSWorkspace.didActivateApplicationNotification,
          object: nil,
          userInfo: [NSWorkspace.applicationUserInfoKey: input.other],
        )
        input.app = input.other
      }
      let events = try [
        input.edge(tap, kVK_ANSI_J, true), input.edge(tap, kVK_ANSI_H, false, pid: oldPID),
        input.edge(tap, kVK_ANSI_K, true), input.edge(tap, kVK_ANSI_J, false),
        input.edge(tap, kVK_ANSI_L, true), input.edge(tap, kVK_ANSI_K, false),
        input.edge(tap, kVK_ANSI_L, false), input.edge(tap, kVK_Tab, false),
      ]
      #expect(events.dropLast().allSatisfy { $0 == nil })
      #expect(events.last??.type == .flagsChanged)
      input.firstCompletion?.resume()
      input.firstCompletion = nil
      let finish = ContinuousClock.now + .seconds(1)
      while actions().count < 4, ContinuousClock.now < finish { await Task.yield() }
      #expect(actions() == [
        "moveFocusToNextWindowOnLeft", "moveFocusToNextWindowDownwards",
        "moveFocusToNextWindowUpwards", "moveFocusToNextWindowOnRight",
      ])
    }

    private func writeDirectionalKeys() throws -> ([(String, String)], URL) {
      let directions = [
        ("h", "moveFocusToNextWindowOnLeft"),
        ("j", "moveFocusToNextWindowDownwards"),
        ("k", "moveFocusToNextWindowUpwards"),
        ("l", "moveFocusToNextWindowOnRight"),
      ]
      let rows = directions.map { key, _ in
        #"""
        {"id":"focus-\#(key)","name":"Focus","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
        "shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}
        """#
      }
      let source = #"""
      [{"id":"example","name":"Example","groups":[{"id":"focus","name":"Focus",\#
      "workflows":[\#(rows.joined(separator: ","))]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      return (directions, url)
    }

    private func approveDirectionalKeys(
      directions: [(String, String)],
      url: URL,
    ) async throws -> ConfigurationDocument {
      let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
      var file = try #require(draft.document.file)
      file.configurations[0].preferredImportedKeyboardGroupIDs = ["focus"]
      for (index, (key, kind)) in directions.enumerated() {
        let id = "step-\(key)"
        let command = #"""
        {"id":"\#(id)","name":"Focus","content":{"windowFocus":{"_0":{"kind":"\#(kind)","meta":{"id":"\#(id)",\#
        "name":"Focus","enabled":true}}}}}
        """#
        file.configurations[0].groups[0].workflows[index].commands = try [
          JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(command.utf8)),
        ]
      }
      await file.migrateLegacyKeyboardTriggers()
      let document = try await ConfigurationWriter.prepareActivationApproval(
        in: ConfigurationReader.parse(JSONEncoder().encode(file)),
      )
      .document
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      #expect(try Set(#require(document.file).approvedImportedKeyboardRoutes(layout: layout).keys) ==
        Set(directions.map { "focus-\($0.0)" }))
      return document
    }
  }
#endif
