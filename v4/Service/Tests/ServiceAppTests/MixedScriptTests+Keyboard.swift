import AppKit
@testable import Configuration
import Foundation
import KeyCodeSystem
import os
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime
#if DEBUG
  import KeyboardTriggers
  @testable import MachPortSystem
#endif

#if DEBUG
  extension MixedScriptTests {
    @Test func `a compiled keyboard grant cannot follow the same file into a launch and return chain`() async throws {
      let fixture = try await Fixture(keyboardBundle: "org.example.Source")
      try Data("FasdUAS inert".utf8).write(to: fixture.home.appending(path: "fixture.scpt"))
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: "config",
        groupID: "scripts",
        workflowID: "compiled",
      )
      let review = try #require(InlineShellApproval.keyboardReview(
        in: fixture.document,
        at: fixture.location,
        workflow: address,
        commandID: "file",
      ))
      try InlineShellApproval.approve(review, at: fixture.location)
      let receipt = try #require(InlineShellApproval
        .approvedKeyboardReviews(in: fixture.document, at: fixture.location)["compiled"])
      let legacy = fixture.home.appending(path: "v3.json")
      let script = try #require(fixture.document.file?.workflow(at: address).commands.first?.legacyPayload)
      try Data(#"""
      [{"id":"config","name":"Test","groups":[{"id":"scripts","name":"Scripts",\#
      "rule":{"allowedBundleIdentifiers":["org.example.Source"]},"workflows":[
        {"id":"compiled","name":"Compiled","execution":"concurrent",\#
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["^","~","@"]}]}},"commands":[
          {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.Target",\#
      "bundleName":"Target","displayName":"Target","path":"/Applications/Target.app"},"meta":{"id":"launch",\#
      "enabled":true,"name":""}}},
          \#(script.source),
          {"systemCommand":{"kind":"activateLastApplication","meta":{"id":"return","enabled":true,"name":""}}}
        ]}
      ]}]}]
      """#.utf8).write(to: legacy)
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      var file = try #require(preview.document.file)
      file.requiresActivationReview = false
      let chain = try ConfigurationReader.parse(file.encoded())
      try chain.source.write(to: fixture.location.url)
      let workflow = try file.workflow(at: address)
      #expect(workflow.commands.map(\.id) == ["launch", "file", "return"])
      #expect(workflow.commands[1].reviewedAppleScriptFile != nil)
      #expect(!receipt.authorizesKeyboardCommand("file", workflow: "compiled", in: chain))
      #expect(InlineShellApproval.approvedKeyboardReviews(in: chain, at: fixture.location).isEmpty)
      #expect(InlineShellApproval
        .keyboardReview(in: chain, at: fixture.location, workflow: address, commandID: "file") == nil)
    }

    @Test(arguments: [
      "success",
      "missing context",
      "secure",
      "revoked",
      "owner removed",
      "different delay",
      "repeat",
      "duplicate",
      "opposite side",
      "selection",
      "added menu",
    ])
    func `timed scoped shell needs an approved Control owner and current context`(scenario: String) async throws {
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      defer { try? FileManager.default.removeItem(at: home) }
      let legacy = try writeTimedShell(bundle: bundle, home: home, scenario: scenario)
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      var file = try #require(preview.document.file)
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      if scenario == "owner removed" { file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil }
      file.requiresActivationReview = false
      let document = try ConfigurationReader.parse(file.encoded())
      try document.source.write(to: location.url)
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
      let review = InlineShellApproval.keyboardReview(in: document, at: location, workflow: address, commandID: "s")
      if ["owner removed", "different delay", "repeat", "duplicate", "opposite side"].contains(scenario) {
        #expect(review == nil)
        return
      }
      let token = try #require(review)
      let binding = try #require(token.binding)
      #expect(binding.prefixHoldMilliseconds == 57 && binding.allowedBundles == [bundle])
      var rules: [KeyboardTriggers.Rule] = []
      _ = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      try verifyControlOwner(bundle: bundle, binding: binding, rules: rules)
      try InlineShellApproval.approve(token, at: location)
      let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
      if scenario == "selection" || scenario == "added menu" {
        try await verifyEditedShell(
          legacy: legacy,
          scenario: scenario,
          layout: layout,
          location: location,
          receipt: receipt,
        )
        return
      }
      if scenario == "revoked" { try InlineShellApproval.revoke(token, at: location) }
      await verifyTimedShellPlayback(
        app: app,
        location: location,
        document: document,
        receipt: receipt,
        scenario: scenario,
      )
    }

    private func writeTimedShell(
      bundle: String,
      home: URL,
      scenario: String,
    ) throws -> URL {
      let legacy = home.appending(path: "legacy.json")
      let root = #"{"key":"Space","modifiers":["^"]}"#
      let tail = scenario == "duplicate"
        ? #"{"key":"+"}"#
        : #"{"key":"n","modifiers":["\#(scenario == "opposite side" ? "r^" : "^")"]}"#
      let options = scenario == "repeat" ? #""allowRepeat":true,"# : ""
      try Data(#"""
      [{"id":"c","name":"Test","groups":[{"id":"g","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
      "workflows":[
        {"id":"owner","name":"Owner","commands":[{"textCommand":{"kind":{"insertText":{"_0":{"input":"sample ",\#
      "mode":"Instant","actions":[],"meta":{"id":"t","name":"","enabled":true}}}}}}],
         "trigger":{"keyboardShortcuts":{"holdDuration":0.05,"shortcuts":[\#(root),{"key":"+"}]}}},
        {"id":"w","name":"Test","execution":"concurrent","commands":[{"scriptCommand":{"kind":"sh",\#
      "source":{"inline":{"_0":"fixture $CURRENT_WORKING_DIRECTORY"}},"meta":{"id":"s","name":"Script",\#
      "enabled":true}}}],
         "trigger":{"keyboardShortcuts":{\#(options)"holdDuration":\#(scenario == "different delay" ? "0.1" : "0.05"),\#
      "shortcuts":[\#(root),\#(tail)]}}}
      ]}]}]
      """#.utf8).write(to: legacy)
      return legacy
    }

    private func verifyControlOwner(
      bundle: String,
      binding: ConfigurationFile.ImportedKeyboardRoute,
      rules: [KeyboardTriggers.Rule],
    ) throws {
      var rules = rules
      let index = try #require(rules.firstIndex { $0.workflowID == "w" })
      let rule = KeyboardActivation.sharedShellRule(rules[index], binding: binding)
      #expect(rule.requiresOwnedPrefix && !rule.allowRepeat && rule.holdDuration == .milliseconds(57))
      rules[index] = rule
      let first = binding.keys[0].signature
      let second = binding.keys[1].signature
      var isolated = KeyboardTriggers.SequenceSession(matcher: .init(rules: [rule]), timeout: .seconds(1))
      #expect(isolated.receive(first, at: .zero, frontmostBundleIdentifier: bundle) == .noMatch)
      for release in [true, false] {
        var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
        #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: bundle) == .partial)
        if release { _ = session.release(keyCode: first.keyCode) }
        #expect(session
          .receive(second, at: .milliseconds(60), frontmostBundleIdentifier: release ? bundle : "other.app") ==
          .noMatch)
      }
      for delay in [56, 57] {
        var session = KeyboardTriggers.SequenceSession(
          matcher: .init(rules: rules),
          timeout: .seconds(1),
          replayEarlyRollover: true,
        )
        #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: bundle) == .partial)
        let result = session.receiveDecision(second, at: .milliseconds(delay), frontmostBundleIdentifier: bundle)
        #expect(result.match == (delay == 57 ? .exact("w") : .noMatch))
        #expect(result.replayTaps == (delay == 57 ? [] : [first, second]))
      }
    }

    private func verifyTimedShellPlayback(
      app: NSRunningApplication,
      location: ConfigurationLocation,
      document: ConfigurationDocument,
      receipt: InlineShellApproval.Review,
      scenario: String,
    ) async {
      let recorder = Recorder()
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        makeScriptDispatcher: {
          var routes = Self.fakeRoutes()
          routes.contextShell = { source, environment in
            #expect(source == "fixture $CURRENT_WORKING_DIRECTORY" && environment ==
              ["CURRENT_WORKING_DIRECTORY": "/fixture"])
            recorder.record("shell")
            return nil
          }
          return .init(routes: routes)
        },
        captureContext: { _, _ in scenario == "missing context" ? [:] : ["CURRENT_WORKING_DIRECTORY": "/fixture"] },
        secureInput: { scenario == "secure" },
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(document)
      let result = try? await runner.run(
        "w",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        keyboardShell: (location, receipt),
      )
      #expect((result == .succeeded) == (scenario == "success"))
      #expect(recorder.effects == (scenario == "success" ? ["shell"] : []))
    }

    private func verifyEditedShell(
      legacy: URL,
      scenario: String,
      layout: KeyCodeSystem.Layout.ShortcutLookup,
      location: ConfigurationLocation,
      receipt: InlineShellApproval.Review,
    ) async throws {
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
      let original = try String(contentsOf: legacy, encoding: .utf8)
      let changed = scenario == "selection"
        ? original.replacingOccurrences(of: "$CURRENT_WORKING_DIRECTORY", with: "$SELECTED_TEXT")
        : original.replacingOccurrences(
          of: #""commands":[{"scriptCommand""#,
          with: #"""
          "commands":[{"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":true},\#
          "tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"Find"}}]}},{"scriptCommand"
          """#,
        )
      try Data(changed.utf8).write(to: legacy)
      var replacement = try #require(try await ConfigurationWriter.prepareLegacyImport(from: legacy).document.file)
      try replacement.importOriginalKeyboardTriggers(in: "g", layout: layout)
      replacement.requiresActivationReview = false
      let edited = try ConfigurationReader.parse(replacement.encoded())
      try edited.source.write(to: location.url)
      #expect(!receipt.authorizesKeyboardCommand("s", workflow: "w", in: edited))
      #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location).isEmpty)
      #expect(InlineShellApproval.keyboardReview(in: edited, at: location, workflow: address, commandID: "s") == nil)
    }
  }
#endif
