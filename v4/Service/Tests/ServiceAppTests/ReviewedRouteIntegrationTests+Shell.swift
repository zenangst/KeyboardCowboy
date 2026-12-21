#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyboardTriggers
  import KeyCodeSystem
  @testable import MachPortSystem
  import os
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  extension ReviewedRouteIntegrationTests {
    @Test(arguments: [false, true])
    func `keyboard shell requires exact current independent consent before consuming`(inherited: Bool) async throws {
      let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      defer { try? FileManager.default.removeItem(at: home) }
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let otherApp = try injectedKeyboardTarget(excluding: bundle)
      let otherBundle = try #require(otherApp.bundleIdentifier)
      let document = try await shellDocument(
        home: home,
        location: location,
        bundle: bundle,
        otherBundle: otherBundle,
        inherited: inherited,
      )
      let fixture = try ShellFixture(document: document, location: location, bundle: bundle)
      try await fixture.exercise(app: app, otherApp: otherApp, otherBundle: otherBundle, inherited: inherited)
    }

    private func shell(_ id: String, key: String, modifiers: String = #""fn""#) -> String {
      let source = ["move", "resize", "second", "pair"].contains(id)
        ? "/fixture/tool --direction west"
        : #"  fixture only\n"#
      return #"""
      {"id":"\#(id)","name":"Workflow","execution":"serial","commands":[{"scriptCommand":{"kind":"sh",\#
      "source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"s","enabled":true,"name":"Shell"}}}],
       "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"\#(key)",\#
      "modifiers":[\#(modifiers)]}]}}}
      """#
    }

    private func shellArchive(home: URL, bundle: String, otherBundle: String, inherited: Bool) -> String {
      let rows = [shell("w", key: "x"), shell("second", key: "x", modifiers: #""@","fn""#)].joined(separator: ",")
      let globalRow = shell("global", key: "x")
      let denyRow = shell("fallback", key: "u")
      let olderGlobal = shell("older", key: "x")
      let pair = shell("pair", key: "q").replacingOccurrences(
        of: #""shortcuts":["#,
        with: #""shortcuts":[{"key":"l","modifiers":["fn"]},"#,
      )
      let sibling = shell("sibling", key: "x").replacingOccurrences(
        of: #""shortcuts":["#,
        with: #""shortcuts":[{"key":"l","modifiers":["fn"]},"#,
      )
      var triple = shell("triple", key: "j").replacingOccurrences(
        of: #"{"key":"j","modifiers":["fn"]}"#,
        with: #"{"key":"Space","modifiers":["fn"]},{"key":","},{"key":"j"}"#,
      )
      if inherited {
        triple = triple.replacingOccurrences(of: #""allowRepeat":false,"#, with: "").replacingOccurrences(
          of: "serial",
          with: "concurrent",
        )
      }
      return #"""
      [{"id":"c","name":"Fixture","groups":[
        {"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)","example.additional"]},\#
      "workflows":[\#(rows)]},
        {"id":"global","name":"Global","workflows":[\#(olderGlobal),\#(globalRow),\#(pair),\#(sibling),
         \#(shell("move", key: "h", modifiers: #""^","fn""#)),\#(shell("resize", key: "h", modifiers: #""~","fn""#)),\#
      \#(triple),
         {"id":"folder","name":"Folder","commands":[{"openCommand":{"path":"\#(home.path)","meta":{"id":"open",\#
      "name":"Folder","enabled":true}}}],
          "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"f"},{"key":"a"}]}}},
         {"id":"incoming","name":"Incoming","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a",\#
      "modifiers":["fn"]},{"key":"l","modifiers":["fn"]}]}}},
         {"id":"sequence","name":"Sequence","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
      "shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"x","modifiers":["fn"]}]}}}]},
        {"id":"timed","name":"Scoped prefix","rule":{"allowedBundleIdentifiers":["\#(otherBundle)"]},"workflows":[
          {"id":"timed-pair","name":"Reserved","commands":[],"trigger":{"keyboardShortcuts":{"holdDuration":0.1,\#
      "allowRepeat":false,"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"x","modifiers":["fn"]}]}}}]},
        {"id":"deny","name":"Fallback","rule":{"disallowedBundleIdentifiers":["\#(bundle)","example.additional"]},\#
      "workflows":[\#(denyRow)]}
      ]}]
      """#
    }

    private func shellDocument(
      home: URL,
      location: ConfigurationLocation,
      bundle: String,
      otherBundle: String,
      inherited: Bool,
    ) async throws -> ConfigurationDocument {
      let legacy = home.appending(path: "legacy.json")
      let bytes = shellArchive(home: home, bundle: bundle, otherBundle: otherBundle, inherited: inherited)
      try Data(bytes.utf8).write(to: legacy)
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      let imported = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let pending = try await ConfigurationWriter.prepareEdit(in: imported) {
        try $0.importOriginalKeyboardTriggers(in: "global", layout: layout)
      }.document
      let before = try #require(imported.file)
      let after = try #require(pending.file)
      let groups = await after.newlyAvailableKeyboardGroups(since: before, layout: layout)
      #expect(groups.scripts == ["Global"])
      #expect(await after.newlyAvailableKeyboardGroups(since: after, layout: layout).scripts.isEmpty)
      #expect(after.requiresActivationReview)
      #expect(!FileManager.default.fileExists(atPath: InlineShellApproval.keyboardApprovalURL(at: location).path))
      let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
      try document.source.write(to: location.url, options: .atomic)
      let tripleAddress = ConfigurationWriter.WorkflowAddress(
        configurationID: "c",
        groupID: "global",
        workflowID: "triple",
      )
      #expect(InlineShellApproval
        .keyboardReview(in: imported, at: location, workflow: tripleAddress, commandID: "s") == nil)
      #expect(InlineShellApproval
        .keyboardReview(in: pending, at: location, workflow: tripleAddress, commandID: "s") == nil)
      if inherited { try verifyInheritedTrigger(document, at: location, tripleAddress: tripleAddress) }
      return document
    }

    private func verifyInheritedTrigger(
      _ document: ConfigurationDocument,
      at location: ConfigurationLocation,
      tripleAddress: ConfigurationWriter.WorkflowAddress,
    ) throws {
      let original = try #require(document.file?.workflow(at: tripleAddress).trigger)
      #expect(!original.source.contains("allowRepeat"))
      var editedSource = try #require(document.file)
      try editedSource.setLiteralInlineShellSource("changed fixture", commandID: "s", at: tripleAddress)
      let editedDocument = try ConfigurationReader.parse(JSONEncoder().encode(editedSource))
      #expect(InlineShellApproval.keyboardReview(
        in: editedDocument,
        at: location,
        workflow: tripleAddress,
        commandID: "s",
      ) == nil)
      for option in [#""allowRepeat":true"#, #""allowRepeat":0"#, #""holdDuration":0.1"#] {
        var changed = try #require(document.file)
        try changed.editWorkflow(at: tripleAddress) {
          $0.trigger = .init(original.source.replacingOccurrences(
            of: #""shortcuts""#,
            with: option + #","shortcuts""#,
          ))
        }
        let invalid = try ConfigurationReader.parse(JSONEncoder().encode(changed))
        #expect(InlineShellApproval
          .keyboardReview(in: invalid, at: location, workflow: tripleAddress, commandID: "s") == nil)
      }
    }
  }
#endif
