import AppKit
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ContextualApplicationRouteTests {
  @Test(arguments: [false, true])
  func `originals require review and keep their window policy`(tiled: Bool) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let tilingField = tiled ? #","tiling":"arrangeQuarters""# : ""
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Apps","workflows":[
      {"id":"open","name":"Browser","commands":[{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.Browser","bundleName":"Browser","displayName":"Browser","path":"/Applications/Browser.app"},"meta":{"id":"a","enabled":true,"name":"Open"}}}],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"b","modifiers":["fn"]}]}}},
      {"id":"focus","name":"Terminal","commands":[{"bundledCommand":{"kind":{"appFocus":{"command":{"id":"f","bundleIdentifer":"org.example.Terminal","createNewWindow":true,"hideOtherApps":true\#(tilingField)}}},"meta":{"id":"step","enabled":true,"name":"Focus"}}}],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"t","modifiers":["fn","@"]}]}}}
    ]},{"id":"other","name":"Scoped","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[
      {"id":"scoped","name":"Reserved","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"b","modifiers":["fn"]}]}}}
    ]}]}]
    """#
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    var file = try #require(draft.file)
    let app = try #require(file.configurations[0].groups[0].workflows[0].commands.first?.editableOpenAppCommand)
    try file.setOpenApp(at: .init(configurationID: "c", groupID: "g", workflowID: "open"), commandID: "a",
                        application: app.application, modifiers: [.switchSpace])
    await file.migrateLegacyKeyboardTriggers()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let workflow = file.configurations[0].groups[0].workflows[1]
    #expect((workflow.importedKeyboardRoute == nil) == tiled)
    let focus = try #require(workflow.commands.first?.editableAppFocus)
    if tiled {
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["focus"] == nil)
      let key = try #require(KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
        .signature(for: .init(key: "t", modifiers: [.function, .leftCommand])))
      let keys = [ConfigurationFile.ImportedKeyboardRoute.Key(display: "fn @ t", code: key.keyCode, flags: key.flags)]
      file.configurations[0].groups[0].workflows[1].importedKeyboardRoute = .init(keys: keys, bundleIdentifier: "org.example.StaleScope", appFocus: focus)
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["focus"] == nil)
      file.configurations[0].groups[0].workflows[1].importedKeyboardRoute = .init(keys: keys, bundleIdentifier: nil, appFocus: focus)
    }
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try await verifyDispatch(approved, tiled: tiled)

    var conflict = try #require(approved.file)
    conflict.configurations[0].groups[1].rule = nil
    let frontmost = try #require(NSWorkspace.shared.frontmostApplication)
    let runner = ServiceRunner(frontmostApplication: { frontmost }, recordAction: { _ in Issue.record("Blocked route dispatched") }, openEditor: {})
    defer { runner.stop() }
    var disabled = try #require(approved.file)
    disabled.configurations[0].groups[0].workflows[0].isEnabled = false
    for (blocked, expected) in [(conflict, ServiceIPC.Failure.unsupportedWorkflow), (disabled, .workflowDisabled)] {
      #expect(blocked.approvedImportedKeyboardRoutes(layout: layout)["open"] == nil)
      try runner.loadConfiguration(ConfigurationReader.parse(blocked.encoded()))
      await #expect(throws: expected) {
        try await runner.run("open", origin: .keyboardTrigger(processIdentifier: frontmost.processIdentifier))
      }
    }
  }

  private func verifyDispatch(_ document: ConfigurationDocument, tiled: Bool) async throws {
    let file = try #require(document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let actions = routes.filter { $0.value.switchSpaceBundleIdentifier != nil || $0.value.appFocus != nil }
    #expect(actions.values.contains { $0.switchSpaceBundleIdentifier != nil })
    #expect(actions.values.contains { $0.appFocus != nil })
    let session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    var recorded: [ServiceRunner.Action] = []
    let runner = ServiceRunner(hasAccessibility: { true }, canPost: { true }, recordAction: { recorded.append($0) }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let pid = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    for (id, route) in actions {
      var matcher = session
      let key = try #require(route.keys.first?.signature)
      let withoutFn = key.flags & ~CGEventFlags.maskSecondaryFn.rawValue
      #expect(matcher.keyDown(.init(keyCode: key.keyCode, flags: withoutFn), isRepeat: false, bundle: "org.example.Unlisted").match == .noMatch)
      for excluded in route.excludedBundleIdentifiers ?? [] {
        #expect(matcher.keyDown(key, isRepeat: false, bundle: excluded).disposition == .passThrough)
      }
      if route.excludedBundleIdentifiers != nil {
        #expect(matcher.keyDown(key, isRepeat: false, bundle: nil).disposition == .passThrough)
      }
      #expect(matcher.keyDown(key, isRepeat: false, bundle: "org.example.Unlisted").match == .exact(id))
      #expect(matcher.keyDown(key, isRepeat: true, bundle: "org.example.Unlisted").match == .noMatch)
      recorded.removeAll()
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: -1)) == .noOp)
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
      #expect(recorded.count == 1)
      switch try #require(recorded.first) {
      case let .application(.open, target, modifiers):
        #expect(target == route.switchSpaceBundleIdentifier && modifiers == [.switchSpace])
      case let .appFocus(focus):
        #expect(focus == route.appFocus && focus.createNewWindow == true && focus.hideOtherApps == true && focus.tiling == (tiled ? .arrangeQuarters : nil))
      default: Issue.record("Unexpected contextual application dispatch")
      }
    }
  }
}
