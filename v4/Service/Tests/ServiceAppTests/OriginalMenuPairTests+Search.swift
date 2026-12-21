#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyCodeSystem
  @testable import ServiceApp
  import Testing

  extension OriginalMenuPairTests {
    @Test(
      arguments: [
        "literal",
        "variable",
        "multiline",
        "enter",
        "paste",
        "concurrent",
        "selection",
        "mixed",
        "delayed",
        "submit",
        "clipboard",
      ],
      [false, true],
    )
    func `menu search requires reviewed literal text or an exact concurrent selection`(
      scenario: String,
      surrounded: Bool,
    ) async throws {
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let concurrent = ["concurrent", "selection", "mixed", "delayed", "submit", "clipboard"].contains(scenario)
      let (input, url) = try writeSearchPair(
        bundle: bundle,
        concurrent: concurrent,
        scenario: scenario,
        surrounded: surrounded,
      )
      defer { try? FileManager.default.removeItem(at: url) }
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
      #expect(!file.hasImportedKeyboardRoutes)
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      if scenario != "literal", scenario != "selection" || surrounded {
        #expect(!file.hasImportedKeyboardRoutes)
        return
      }
      let reviewed = try await ConfigurationWriter
        .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
        .document
      let route = try #require(reviewed.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"])
      #expect(route.searchFieldText == input && route.dispatchesRepeat == (concurrent ? nil : true))
      #expect((route.concurrentSelection == true) == concurrent && route.concurrentMenus == nil)
      if concurrent {
        var stale = try #require(reviewed.file)
        stale.configurations[0].groups[0].workflows[0].execution = "serial"
        #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
      }
      try await verifySearchEffects(
        app: app,
        input: input,
        reviewed: reviewed,
        surrounded: surrounded,
      )
    }

    private func writeSearchPair(
      bundle: String,
      concurrent: Bool,
      scenario: String,
      surrounded: Bool,
    ) throws -> (String, URL) {
      let input = switch scenario {
      case "variable", "selection", "delayed", "submit": "$SELECTED_TEXT"
      case "mixed": "find $SELECTED_TEXT"
      case "clipboard": "$PASTEBOARD"
      case "multiline": #"one\ntwo"#
      default: "fixture "
      }
      let delay = !concurrent || scenario == "delayed" ? #","delay":50"# : ""
      let actions = scenario == "enter" || scenario == "submit" ? #"["insertEnter"]"# : "[]"
      let lead = surrounded ?
        #"""
        {"menuBarCommand":{"meta":{"id":"show","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
        {"menuItem":{"name":"Show"}}]}},
        """# :
        ""
      let tail = surrounded ?
        #"""
        ,{"menuBarCommand":{"meta":{"id":"return","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
        {"menuItem":{"name":"Editor"}}]}}
        """# :
        ""
      let source = #"""
      [{"id":"c","name":"Test","groups":[{"id":"g","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
      "workflows":[
        {"id":"pair","name":"Search","execution":"\#(concurrent ? "concurrent" : "serial")",
         "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"m","modifiers":["^"]}]}},
         "commands":[
          \#(lead)
          {"menuBarCommand":{"meta":{"id":"open","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
      {"menuItem":{"name":"Find"}}]}},
          {"textCommand":{"kind":{"insertText":{"_0":{"input":"\#(input)",\#
      "mode":"\#(scenario == "paste" ? "Paste" : "Instant")","actions":\#(actions),"meta":{"id":"text","name":"",\#
      "enabled":true\#(delay)}}}}}}
          \#(tail)
         ]}
      ]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url, options: .withoutOverwriting)
      return (input, url)
    }

    private func verifySearchEffects(
      app: NSRunningApplication,
      input: String,
      reviewed: ConfigurationDocument,
      surrounded: Bool,
    ) async throws {
      var effects: [String] = []
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        canPost: { true },
        recordAction: { action in
          switch action {
          case let .originalMenuBar(menu): effects.append(menu.meta.id)
          case let .searchFieldText(value): effects.append(value)
          default: Issue.record("Unexpected action")
          }
        },
        openEditor: {},
      )
      defer { runner.stop() }
      runner.loadConfiguration(reviewed)
      _ = try await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
      #expect(effects == (surrounded ? ["show", "open", input, "return"] : ["open", input]))
    }
  }
#endif
