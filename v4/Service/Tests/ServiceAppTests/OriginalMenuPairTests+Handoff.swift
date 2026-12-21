#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyCodeSystem
  @testable import ServiceApp
  import Testing

  extension OriginalMenuPairTests {
    @Test(arguments: ["serial", "concurrent", "delayed"])
    func `menu arrangement requires reviewed immediate serial handoff`(scenario: String) async throws {
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let source = #"""
      [{"id":"c","name":"Test","groups":[{"id":"g","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
      "workflows":[
        {"id":"pair","name":"Arrange","execution":"\#(scenario == "concurrent" ? "concurrent" : "serial")",
         "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"o","modifiers":["r@"]}]}},
         "commands":[
          {"menuBarCommand":{"meta":{"id":"open","name":"","enabled":true,"delay":\#(scenario == "delayed" ? 50 : 0)},\#
      "tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"New"}}]}},
          {"windowTilingCommand":{"kind":"arrangeRightLeft","meta":{"id":"tile","name":"Tile","enabled":true}}}
         ]}
      ]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: url) }
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
      #expect(!file.hasImportedKeyboardRoutes)
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      if scenario != "serial" {
        #expect(!file.hasImportedKeyboardRoutes)
        return
      }
      let reviewed = try await ConfigurationWriter
        .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
        .document
      let route = try #require(reviewed.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"])
      #expect(route.newWindowTiling == .arrangeRightLeft && route.dispatchesRepeat == true)
      var effects: [String] = []
      let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, recordAction: { action in
        guard case let .menuAndTileNewWindow(menu, kind) = action else {
          Issue.record("Unexpected action")
          return
        }

        effects.append(menu.meta.id + ":" + kind.rawValue)
      }, openEditor: {})
      defer { runner.stop() }
      runner.loadConfiguration(reviewed)
      _ = try await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
      #expect(effects == ["open:arrangeRightLeft"])
    }

    @Test(arguments: ["visible", "hidden", "missing", "focus", "error", "chooserMissing"])
    func `serial menu pair accepts an already visible toolbar without picking Hide`(scenario: String) async throws {
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let source = #"""
      [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
      "workflows":[
        {"id":"pair","name":"Menus","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a",\#
      "modifiers":["^"]}]}},
         "commands":[
          {"menuBarCommand":{"meta":{"id":"show","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
      {"menuItem":{"name":"Show Toolbar"}}]}},
          {"menuBarCommand":{"meta":{"id":"choose","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Tools"}},\#
      {"menuItem":{"name":"Choose"}}]}}
         ]}
      ]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: url) }
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      let approved = try await ConfigurationWriter
        .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
        .document
      var calls: [String] = []
      let runner = ServiceRunner(
        frontmostApplication: { scenario == "focus" && !calls.isEmpty ? nil : app },
        hasAccessibility: { true },
        pickOriginalMenuBar: { menu, _ in
          calls.append(menu.meta.id)
          if scenario == "error" { throw CocoaError(.fileReadUnknown) }
          return menu.meta.id == "show" ? scenario == "hidden" : scenario != "chooserMissing"
        },
        toolbarVisible: { _ in scenario != "missing" },
        openEditor: {},
      )
      defer { runner.stop() }
      runner.loadConfiguration(approved)
      do {
        let outcome = try await runner.run(
          "pair",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          matchedApplication: app,
        )
        #expect(outcome == (["visible", "hidden"].contains(scenario) ? .succeeded : .noOp))
      } catch { #expect(["error", "focus"].contains(scenario)) }
      #expect(calls == (["visible", "hidden", "chooserMissing"].contains(scenario) ? ["show", "choose"] : ["show"]))
    }

    @Test(arguments: ["menu", "timed", "escape", "multi"], [true, false])
    func `reviewed serial menu handoffs require a successful first step`(lead: String, succeeds: Bool) async throws {
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let first = switch lead {
      case "escape": #"""
        {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"⎋"}]}}},\#
        "meta":{"id":"first","name":"Escape","enabled":true,"delay":20}}}
        """#
      case "multi": #"""
        {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"⎋"},{"key":"f"}]}}},\#
        "meta":{"id":"first","name":"Keys","enabled":true}}}
        """#
      default: #"""
        {"menuBarCommand":{"meta":{"id":"first","name":"First","enabled":true,"delay":20},\#
        "tokens":[{"menuItem":{"name":"File"}}]}}
        """#
      }
      let timing = lead == "timed" ? #""holdDuration":0.05,"# : ""
      let source = #"""
      [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
      "workflows":[
        {"id":"pair","name":"Menus","execution":"serial","trigger":{"keyboardShortcuts":{\#(timing)"allowRepeat":\#
      false,\#
      "shortcuts":[{"key":"a","modifiers":["fn"]}]}},
         "commands":[
          \#(first),
          {"menuBarCommand":{"meta":{"id":"second","name":"Second","enabled":true,"delay":30},\#
      "tokens":[{"menuItem":{"name":"Edit"}}]}}
         ]}
      ]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url)
      defer { try? FileManager.default.removeItem(at: url) }

      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
      #expect(!file.hasImportedKeyboardRoutes)
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      let draft = try ConfigurationReader.parse(JSONEncoder().encode(file))
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft).document
      let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"])
      #expect(route.keyboardPairDigest != nil && route.dispatchesRepeat == nil)
      #expect(route.menuHoldDuration == (lead == "timed" ? 0.05 : nil))
      #expect(route.prefixHoldMilliseconds == nil)

      try await verifySerialHandoff(app: app, approved: approved, succeeds: succeeds)
    }

    private func verifySerialHandoff(
      app: NSRunningApplication,
      approved: ConfigurationDocument,
      succeeds: Bool,
    ) async throws {
      var recorded: [String] = []
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        canPost: { true },
        pickOriginalMenuBar: { menu, target in
          #expect(target == app)
          recorded.append(menu.meta.id)
          return succeeds
        }, postKeyboardSequence: { sequence, _, target in
          #expect(target == app)
          recorded.append(sequence.meta.id)
          return succeeds
        },
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(approved)
      #expect(try await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      ) == (succeeds ? .succeeded : .noOp))
      #expect(recorded == (succeeds ? ["first", "second"] : ["first"]))
    }
  }
#endif
