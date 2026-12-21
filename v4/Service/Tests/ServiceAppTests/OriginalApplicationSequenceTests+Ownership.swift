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
    @Test(arguments: [
      #"{"key":"Space","modifiers":["fn"]},{"key":","}"#,
      #"{"key":"⇥","modifiers":["^"]}"#,
    ])
    func `shared app open preserves its path and unavailable siblings`(prefix: String) async throws {
      let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
      let path = "/System/Library/CoreServices/Finder.app"
      let source = #"""
      [{"id":"c","name":"Test","groups":[{"id":"apps","name":"Apps","workflows":[
        {"id":"open","name":"Open","trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\#(prefix),\#
      {"key":"d"}]}},
         "commands":[{"applicationCommand":{"action":"open","modifiers":["switchSpace"],\#
      "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
      "path":"\#(path)"},"meta":{"id":"a","name":"Open","enabled":true}}}]},
        {"id":"blocked","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix),{"key":"z"}]}},\#
      "commands":[{"futureCommand":{}}]}
      ]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(source.utf8).write(to: url)
      defer { try? FileManager.default.removeItem(at: url) }
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
      var file = try #require(draft.file)
      try file.importOriginalKeyboardTriggers(in: "apps", layout: layout)
      let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
      let doc = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
      var rules: [KeyboardTriggers.Rule] = []
      let routes = try #require(doc.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      let route = try #require(routes["open"])
      #expect(route.claimsSharedPrefix == true && route.retainWhileModifierHeld != true)
      #expect(rules.contains { $0.workflowID == "blocked" && !$0.isAvailable })
      var matcher = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      for key in route.keys.dropLast() {
        #expect(matcher.receive(key.signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .partial)
      }
      let leaf = try #require(route.keys.last)
      #expect(matcher
        .receive(leaf.signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .exact("open"))
      var calls = 0
      let runner = ServiceRunner(frontmostApplication: { app }, recordAction: { action in
        guard case let .originalApplicationOpen(saved, _) = action else { Issue.record("Unexpected action"); return }

        #expect(saved.application.path == path && saved.modifiers == [.switchSpace])
        calls += 1
      }, openEditor: { Issue.record("Unexpected editor") })
      defer { runner.stop() }
      runner.loadConfiguration(doc)
      #expect(try await runner
        .run("open", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
      #expect(calls == 1)
    }

    @Test func `retained application prefix still respects the new app's unavailable leaf`() {
      let fn = CGEventFlags.maskSecondaryFn.rawValue
      let root = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_A), flags: fn)
      let first = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_C), flags: fn)
      let next = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_X), flags: fn)
      var matcher = KeyboardActivation.MatchingSession(rules: [
        .init(workflowID: "calendar-open", signature: root, continuation: [first], retainWhileModifierHeld: true),
        .init(workflowID: "editor-open", signature: root, continuation: [next], retainWhileModifierHeld: true),
        .init(
          workflowID: "editor-window",
          signature: root,
          allowedBundleIdentifiers: ["org.example.Editor"],
          continuation: [next],
          isAvailable: false,
        ),
        .init(workflowID: "standalone-close", signature: next),
      ])
      #expect(matcher.decide(root, at: .zero, pid: 1, bundleID: "org.example.Other").match == .partial)
      #expect(matcher.decide(first, at: .zero, pid: 1, bundleID: "org.example.Other").match == .exact("calendar-open"))
      #expect(matcher.retainsAcrossFocus)
      let unavailable = matcher.decide(next, at: .zero, pid: 2, bundleID: "org.example.Editor")
      #expect(unavailable.match == .unavailable && unavailable.disposition == .suppress)
      #expect(matcher.pendingChordCount == 0)
      #expect(matcher.decide(next, at: .zero, pid: 2, bundleID: "org.example.Editor")
        .match == .exact("standalone-close"))
      #expect(matcher.decide(root, at: .zero, pid: 1, bundleID: "org.example.Other").match == .partial)
      #expect(matcher.decide(first, at: .zero, pid: 1, bundleID: "org.example.Other").match == .exact("calendar-open"))
      #expect(matcher.decide(next, at: .zero, pid: 3, bundleID: "org.example.New").match == .exact("editor-open"))
      matcher.modifiersChanged(flags: 0)
      #expect(matcher.pendingChordCount == 0)
    }
  }
#endif
