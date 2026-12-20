#if DEBUG
import AppKit
@testable import Configuration
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
struct OriginalMenuPairTests {
  @Test(arguments: ["success", "missing", "window", "permission", "focus", "repeat", "submit", "bare", "delay"])
  func `concurrent menu then key requires a successful pick in the same window`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let modifiers = scenario == "bare" ? "[]" : #"["^"]"#
    let delay = scenario == "delay" ? #","delay":30"# : ""
    let json = #"""
    [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
    "workflows":[
      {"id":"pair","name":"Complete","execution":"concurrent",\#
    "trigger":{"keyboardShortcuts":{"allowRepeat":\#(scenario == "repeat"),"shortcuts":[{"key":"n",\#
    "modifiers":["~"]}]}},
       "commands":[{"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":true\#(delay)},\#
    "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Dismiss"}}]}},
       {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == "submit" ? "↩" : "Space")","modifiers":\#(modifiers)}]}}},\#
    "meta":{"id":"key","name":"","enabled":true}}}]}
    ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if ["repeat", "submit", "bare", "delay"].contains(scenario) {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"])
    #expect(route.concurrentMenuKey == true && route.dispatchesRepeat == nil)
    var changed = try #require(approved.file)
    changed.configurations[0].groups[0].workflows[0].execution = "serial"
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
    var calls: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { scenario == "focus" && !calls.isEmpty ? nil : app },
      hasAccessibility: { true },
      canPost: { scenario != "permission" || calls.isEmpty },
      focusedButtonWindow: { target in
        .init(
          id: scenario == "window" && !calls.isEmpty ? 2 : 1,
          pid: target.processIdentifier,
          launchDate: target.launchDate
        )
      },
      pickOriginalMenuBar: { menu, target in
        #expect(target == app)
        calls.append(menu.meta.id)
        return scenario != "missing"
      }, postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        calls.append(sequence.meta.id)
        return true
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    do {
      _ = try await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    } catch { #expect(["window", "permission", "focus"].contains(scenario)) }
    #expect(calls == (scenario == "success" ? ["menu", "key"] : ["menu"]))
  }

  @Test(arguments: ["pair", "triple", "delayed", "focus", "error"])
  func `concurrent menus try every saved path but stop on target loss or errors`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let ids = scenario == "pair" ? ["one", "two"] : ["one", "two", "three"]
    let delay = scenario == "delayed" ? #","delay":20"# : ""
    let menus = ids.map { id in
      #"""
      {"menuBarCommand":{"meta":{"id":"\#(id)","name":"","enabled":true\#(delay)},\#
      "tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"\#(id)"}}]}}
      """#
    }
    let json = #"""
    [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
    "workflows":[
      {"id":"menus","name":"Menus","execution":"concurrent","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a",\#
    "modifiers":["@"]}]}},
       "commands":[\#(menus.joined(separator: ","))]}
    ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if scenario == "delayed" {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["menus"])
    #expect(route.concurrentMenus == true && route.dispatchesRepeat == true)
    var changed = try #require(approved.file)
    changed.configurations[0].groups[0].workflows[0].execution = "serial"
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["menus"] == nil)
    var calls: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { scenario == "focus" && !calls.isEmpty ? nil : app },
      hasAccessibility: { true },
      pickOriginalMenuBar: { menu, target in
        #expect(target == app)
        calls.append(menu.meta.id)
        if scenario == "error" { throw CocoaError(.fileReadUnknown) }
        return menu.meta.id == "two"
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let stopped = scenario == "focus" || scenario == "error"
    do {
      let outcome = try await runner.run(
        "menus",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
      #expect(stopped || outcome == .succeeded)
    } catch { #expect(stopped) }
    #expect(calls == (stopped ? ["one"] : ids))
  }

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
      "clipboard"
    ],
    [false, true]
  )
  func `menu search requires reviewed literal text or an exact concurrent selection`(
    scenario: String,
    surrounded: Bool
  ) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let concurrent = ["concurrent", "selection", "mixed", "delayed", "submit", "clipboard"].contains(scenario)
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
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    let route = try #require(reviewed.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"])
    #expect(route.searchFieldText == input && route.dispatchesRepeat == (concurrent ? nil : true))
    #expect((route.concurrentSelection == true) == concurrent && route.concurrentMenus == nil)
    if concurrent {
      var stale = try #require(reviewed.file)
      stale.configurations[0].groups[0].workflows[0].execution = "serial"
      #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
    }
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
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(reviewed)
    _ = try await runner.run(
      "pair",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(effects == (surrounded ? ["show", "open", input, "return"] : ["open", input]))
  }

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
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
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
      matchedApplication: app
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
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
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
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    do {
      let outcome = try await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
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
      {"id":"pair","name":"Menus","execution":"serial","trigger":{"keyboardShortcuts":{\#(timing)"allowRepeat":false,\#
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
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner.run(
      "pair",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    ) == (succeeds ? .succeeded : .noOp))
    #expect(recorded == (succeeds ? ["first", "second"] : ["first"]))
  }
}
#endif
