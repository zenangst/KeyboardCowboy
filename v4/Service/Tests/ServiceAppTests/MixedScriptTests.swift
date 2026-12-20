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

@MainActor
struct MixedScriptTests {
  @Test(arguments: [
    "file:///fixture/a%20b/$HOME/report.txt",
    "file:///fixture/project/",
    "https://example.invalid/file"
  ])
  func `explicit working directory open passes one literal URL to the saved handler or nothing`(
    _ document: String
  ) async throws {
    let source = Data(#"""
    [{"id":"c","name":"Test","groups":[{"id":"g","name":"Test","workflows":[
      {"id":"directory","name":"Directory","execution":"serial","commands":[{"openCommand":{
        "application":{"bundleIdentifier":"org.example.terminal","bundleName":"Terminal","displayName":"Terminal",\#
    "path":"/Applications/Fixture.app"},
        "path":"$CURRENT_WORKING_DIRECTORY","meta":{"id":"open","name":"Open","enabled":true}}}]}
    ]}]}]
    """#.utf8)
    let legacy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try source.write(to: legacy, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: legacy) }
    let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    var opened: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { NSRunningApplication.current }, hasAccessibility: { true },
      captureContext: { references, _ in
        #expect(references == [.currentWorkingDirectory])
        return ServiceWorkflowContext.documentVariables(document, references: references)
      },
      openSavedDestination: { url, bundle in
        #expect(bundle == "org.example.terminal" && url.isFileURL)
        opened.append(url.path)
        return true
      },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(preview.document)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("directory") }
    #expect(opened.isEmpty)
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: preview.document)
    runner.loadConfiguration(reviewed.document)
    if document.hasPrefix("https:") {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("directory") }
      #expect(opened.isEmpty)
    } else {
      #expect(try await runner.run("directory") == .succeeded)
      #expect(opened == [document.hasSuffix("/") ? "/fixture/project" : "/fixture/a b/$HOME"])
    }
  }

  @Test(arguments: [
    "success",
    "singleGrant",
    "manual",
    "missingDate",
    "staleOrigin",
    "launchFailed",
    "otherBundle",
    "wrongGeneration",
    "interruptedLaunch",
    "changedBytes",
    "changedPath",
    "revoked",
    "reapproved",
    "scriptFailed",
    "otherApp",
    "restoredPair",
    "relaunch",
    "originExited",
    "changedAfterScript",
    "returnFailed",
    "returnInterrupted"
  ])
  func `compiled handoff requires continuous observed generations and a separate current chain receipt`(
    _ scenario: String
  ) async throws {
    typealias History = PreviousWindowFocus.ApplicationHistory
    let source = History.Entry(
      bundleID: "fixture.source",
      pid: 10,
      launchDate: scenario == "missingDate" ? nil : .distantPast
    )
    let target = History.Entry(bundleID: "fixture.target", pid: 20, launchDate: .distantPast)
    let other = History.Entry(bundleID: "fixture.other", pid: 30, launchDate: .distantPast)
    let restarted = History.Entry(bundleID: target.bundleID, pid: target.pid, launchDate: .distantFuture)
    let fixture = try await Fixture()
    let file = fixture.home.appending(path: "inert.scpt")
    let copy = fixture.home.appending(path: "copy.scpt")
    let bytes = Data("FasdUAS inert".utf8)
    try bytes.write(to: file)
    try bytes.write(to: copy)
    var observed = History()
    observed.record(source)
    let before = observed
    var front = source
    var effects: [String] = []
    let chain = UUID(), single = UUID(), manual = UUID()
    if scenario == "staleOrigin" { observed.record(other); observed.record(source) }
    let result = try await before.runCompiledHandoff(
      from: source, to: target.bundleID, history: { observed }, frontmost: { front },
      running: { entry in !(scenario == "originExited" && entry == source && effects.count == 2) },
      chainGeneration: chain, authorizedChain: {
        if scenario == "revoked", effects.count == 2 { return nil }
        let generation = switch scenario {
        case "singleGrant": single
        case "manual": manual
        case "reapproved" where effects.count == 2: UUID()
        default: chain
        }
        let path = scenario == "changedPath" && !effects.isEmpty ? copy : file
        return try (generation, AppleScript.CompiledFileSnapshot(at: path.path))
      },
      launch: {
        effects.append("launch")
        if scenario == "launchFailed" { return nil }
        if scenario == "interruptedLaunch" { observed.record(other); observed.record(source) }
        if scenario == "changedBytes" { try Data("FasdUAS changed".utf8).write(to: file) }
        front = scenario == "otherBundle" ? other : target
        observed.record(front)
        return scenario == "wrongGeneration" ? restarted : front
      },
      execute: { script in
        #expect(script.bytes == bytes && script.path == file.path)
        effects.append("script")
        if scenario == "otherApp" { front = other; observed.record(other) }
        if scenario == "restoredPair" { observed.record(other); observed.record(source); observed.record(target) }
        if scenario == "relaunch" { observed.record(restarted); observed.record(target) }
        if scenario == "changedAfterScript" { try Data("FasdUAS changed".utf8).write(to: file) }
        observed.record(front)
        return scenario != "scriptFailed"
      },
      restore: { from, to in
        #expect(from == target && to == source)
        effects.append("return")
        if scenario == "returnInterrupted" { observed.record(other) }
        front = source
        observed.record(source)
        return scenario != "returnFailed"
      },
    )
    let expected: [String] = switch scenario {
    case "singleGrant", "manual", "missingDate", "staleOrigin": []
    case "launchFailed", "otherBundle", "wrongGeneration", "interruptedLaunch", "changedBytes",
         "changedPath": ["launch"]
    case "success", "returnFailed", "returnInterrupted": ["launch", "script", "return"]
    default: ["launch", "script"]
    }
    #expect(effects == expected)
    #expect(result == (scenario == "success"))
  }

  @Test(arguments: ["selection", "pasteboard", "directory", "directoryAndSelection"])
  func `mixed shell review never grants disclosure or keyboard execution through a document variable`(
    _ scenario: String
  ) async throws {
    let fixture = try await Fixture()
    let directory = scenario == "directory"
    let source = switch scenario {
    case "selection": "fixture $SELECTED_TEXT"
    case "pasteboard": "fixture $PASTEBOARD"
    case "directoryAndSelection": "fixture $CURRENT_WORKING_DIRECTORY $SELECTED_TEXT"
    default: "fixture $CURRENT_WORKING_DIRECTORY"
    }
    let metadata = directory ? #""delay":50,"notification":"capsule""# : #""variableName":"INPUT""#
    let output = directory ? "" : #"""
    ,{"textCommand":{"kind":{"insertText":{"_0":{"input":"$INPUT","mode":"Instant","actions":[],"meta":{"id":"text",\#
    "name":"","enabled":true}}}}}},
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"id":"key","key":"⌫"}]}}},\#
    "meta":{"id":"disabled","enabled":false,"name":""}}}
    """#
    let url = fixture.home.appending(path: "mixed.json")
    try Data(#"""
    [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Group",\#
    "rule":{"allowedBundleIdentifiers":["org.example.App"]},"workflows":[
      {"id":"mixed","name":"Mixed","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
    "shortcuts":[{"key":"p","modifiers":["@"]}]}},"commands":[
        {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"s",\#
    "name":"Fixture","enabled":true,\#(metadata)}}},
        {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":""},\#
    "tokens":[{"menuItem":{"name":"Fixture"}}]}}\#(output)
      ]}
    ]}]}]
    """#.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(draft.document.file)
    file.requiresActivationReview = false
    let document = try ConfigurationReader.parse(file.encoded())
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "mixed")
    let commands = try file.workflow(at: address).commands
    #expect(commands.map(\.isEffectivelyEnabled) == (directory ? [true, true] : [true, true, true, false]))
    #expect(commands.allSatisfy { $0.legacyPayload != nil })
    let manual = InlineShellApproval.review(in: document, at: fixture.location, workflow: address, commandID: "s")
    #expect((manual != nil) == directory)
    if let manual {
      #expect(manual.source == source && manual.binding == nil)
      #expect(!InlineShellApproval.isApproved(manual, at: fixture.location))
    }
    #expect(InlineShellApproval
      .keyboardReview(in: document, at: fixture.location, workflow: address, commandID: "s") == nil)
  }

  @Test(arguments: [
    Fixture.firstSource, "cat <<'LITERAL'\n$DIRECTORY\nLITERAL\ncat <<EXPAND\n'$FILEPATH'\nEXPAND",
    "cat <\\\n<'LITERAL'\n$DIRECTORY\nLITERAL\ncat <\\\n<EXPAND\n'$FILEPATH'\nEXPAND",
    "cat <<-\\\n  'LITERAL'\n\t$DIRECTORY\n\tLITERAL\ncat <<-\\\n\tEXPAND\n\t'$FILEPATH'\n\tEXPAND",
    "cat <<EOF\n'$FILEPATH'\nE\\\nOF\necho '$DIRECTORY'",
    "printf '%s' $FILE\\\nPATH_SUFFIX \"$FILE\\\nPATH\"",
    #"echo "`printf '%s' '$DIRECTORY' "$FILEPATH"`""#,
  ])
  func `mixed inline shells require individual approvals before any command runs and preserve order`(
    firstSource: String
  ) async throws {
    let fixture = try await Fixture(firstSource: firstSource)
    let recorder = Recorder()
    let documentAvailable = OSAllocatedUnfairLock(initialState: false)
    let value = "/tmp/a b;$(printf injected)"
    let runner = ServiceRunner(
      frontmostApplication: { NSRunningApplication.current },
      hasAccessibility: { true },
      makeScriptDispatcher: {
        var routes = Self.fakeRoutes()
        routes.contextShell = { source, environment in
          #expect(source == firstSource && environment == ["FILEPATH": value])
          recorder.record("first shell")
          return nil
        }
        routes.shellInline = { source in
          #expect(source == Fixture.secondSource)
          recorder.record("second shell")
          return nil
        }
        return .init(routes: routes)
      },
      captureContext: { references, _ in
        #expect(references == [.filePath])
        return documentAvailable.withLock { $0 } ? ["FILEPATH": value, "PASTEBOARD": "unrelated"] : [:]
      },
      openSavedDestination: { url, _ in
        #expect(url.absoluteString == Fixture.destination)
        recorder.record("open")
        return true
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: fixture.location)
    }
    #expect(recorder.effects.isEmpty)

    try InlineShellApproval.approve(fixture.review(commandID: "first"), at: fixture.location)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: fixture.location)
    }
    #expect(recorder.effects.isEmpty)

    try InlineShellApproval.approve(fixture.review(commandID: "second"), at: fixture.location)
    #expect(try await runner.run("mixed", cliLocation: fixture.location) == .noOp)
    #expect(recorder.effects.isEmpty)
    documentAvailable.withLock { $0 = true }
    #expect(try await runner.run("mixed", cliLocation: fixture.location) == .succeeded)
    #expect(recorder.effects == ["first shell", "open", "second shell"])

    try InlineShellApproval.revoke(fixture.review(commandID: "second"), at: fixture.location)
    recorder.clear()
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("mixed", cliLocation: fixture.location)
    }
    #expect(recorder.effects.isEmpty)
  }

  @Test func `compiled AppleScript dispatch is manual and pinned to reviewed bytes`() async throws {
    let fixture = try await Fixture()
    let file = fixture.home.appending(path: "fixture.scpt")
    let bytes = Data("FasdUAS fixture".utf8)
    try bytes.write(to: file)
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config",
      groupID: "group",
      workflowID: "compiled"
    )
    let token = try #require(InlineShellApproval.review(
      in: fixture.document,
      at: fixture.location,
      workflow: address,
      commandID: "file"
    ))
    #expect(InlineShellApproval.keyboardReview(
      in: fixture.document,
      at: fixture.location,
      workflow: address,
      commandID: "file"
    ) == nil)
    var calls = 0
    let runner = ServiceRunner(makeScriptDispatcher: {
      var routes = Self.fakeRoutes()
      routes.reviewedAppleScriptFile = { snapshot in
        #expect(snapshot.bytes == bytes)
        calls += 1
        return nil
      }
      return .init(routes: routes)
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("compiled", cliLocation: fixture.location)
    }
    try InlineShellApproval.approve(token, at: fixture.location)
    #expect(try await runner.run("compiled", cliLocation: fixture.location) == .succeeded)
    try Data("FasdUAS replacement".utf8).write(to: file, options: .atomic)
    #expect(InlineShellApproval.approvedSource(for: token, at: fixture.location) == nil)
    #expect(throws: InlineShellApproval.Failure.self) { try InlineShellApproval.approve(token, at: fixture.location) }
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("compiled", cliLocation: fixture.location)
    }
    #expect(calls == 1)
  }

  #if DEBUG
  @Test func `a compiled keyboard grant cannot follow the same file into a launch and return chain`() async throws {
    let fixture = try await Fixture(keyboardBundle: "org.example.Source")
    try Data("FasdUAS inert".utf8).write(to: fixture.home.appending(path: "fixture.scpt"))
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config",
      groupID: "scripts",
      workflowID: "compiled"
    )
    let review = try #require(InlineShellApproval.keyboardReview(
      in: fixture.document,
      at: fixture.location,
      workflow: address,
      commandID: "file"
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
    "added menu"
  ])
  func `timed scoped shell needs an approved Control owner and current context`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }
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
    "source":{"inline":{"_0":"fixture $CURRENT_WORKING_DIRECTORY"}},"meta":{"id":"s","name":"Script","enabled":true}}}],
       "trigger":{"keyboardShortcuts":{\#(options)"holdDuration":\#(scenario == "different delay" ? "0.1" : "0.05"),\#
    "shortcuts":[\#(root),\#(tail)]}}}
    ]}]}]
    """#.utf8).write(to: legacy)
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
        .receive(second, at: .milliseconds(60), frontmostBundleIdentifier: release ? bundle : "other.app") == .noMatch)
    }
    for delay in [56, 57] {
      var session = KeyboardTriggers.SequenceSession(
        matcher: .init(rules: rules),
        timeout: .seconds(1),
        replayEarlyRollover: true
      )
      #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: bundle) == .partial)
      let result = session.receiveDecision(second, at: .milliseconds(delay), frontmostBundleIdentifier: bundle)
      #expect(result.match == (delay == 57 ? .exact("w") : .noMatch))
      #expect(result.replayTaps == (delay == 57 ? [] : [first, second]))
    }
    try InlineShellApproval.approve(token, at: location)
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    if scenario == "selection" || scenario == "added menu" {
      let original = try String(contentsOf: legacy, encoding: .utf8)
      let changed = scenario == "selection"
        ? original.replacingOccurrences(of: "$CURRENT_WORKING_DIRECTORY", with: "$SELECTED_TEXT")
        : original.replacingOccurrences(
          of: #""commands":[{"scriptCommand""#,
          with: #"""
          "commands":[{"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":true},\#
          "tokens":[{"menuItem":{"name":"View"}},{"menuItem":{"name":"Find"}}]}},{"scriptCommand"
          """#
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
      return
    }
    if scenario == "revoked" { try InlineShellApproval.revoke(token, at: location) }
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
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let result = try? await runner.run(
      "w",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      keyboardShell: (location, receipt)
    )
    #expect((result == .succeeded) == (scenario == "success"))
    #expect(recorder.effects == (scenario == "success" ? ["shell"] : []))
  }

  @Test(arguments: [
    "scoped",
    "shared",
    "missing",
    "repeat",
    "unowned",
    "changed",
    "revoked",
    "secure",
    "cancel",
    "late change",
    "family",
    "family partial",
    "family revoked",
    "family changed",
    "family duplicate",
    "family repeat",
    "family unowned"
  ])
  func `compiled keyboard script requires pinned bytes and independent grant`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let family = scenario.hasPrefix("family")
    let shared = family || scenario == "shared" || scenario == "unowned"
    let fixture = try await Fixture(
      keyboardBundle: bundle,
      shared: shared,
      repeatEnabled: scenario == "repeat",
      owner: !scenario.hasSuffix("unowned"),
      family: family ? scenario : nil
    )
    let file = fixture.home.appending(path: "fixture.scpt")
    let bytes = Data("FasdUAS inert".utf8)
    if scenario != "missing" { try bytes.write(to: file) }
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config",
      groupID: "scripts",
      workflowID: "compiled"
    )
    let candidate = InlineShellApproval.keyboardReview(
      in: fixture.document,
      at: fixture.location,
      workflow: address,
      commandID: "file"
    )
    if ["missing", "repeat", "unowned", "family duplicate", "family repeat", "family unowned"].contains(scenario) {
      #expect(candidate == nil)
      return
    }
    let review = try #require(candidate)
    #expect(review.compiledAppleScript?.bytes == bytes)
    #expect((review.binding?.claimsSharedPrefix == true) == shared)
    let manual = try #require(InlineShellApproval.review(
      in: fixture.document,
      at: fixture.location,
      workflow: address,
      commandID: "file"
    ))
    try InlineShellApproval.approve(manual, at: fixture.location)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).isEmpty)
    try InlineShellApproval.revoke(manual, at: fixture.location)
    try InlineShellApproval.approve(review, at: fixture.location)
    #expect(!InlineShellApproval.isApproved(manual, at: fixture.location))
    var siblings: [InlineShellApproval.Review] = []
    if family {
      #expect(review.reservedLeaves.map(\.display).sorted() == ["1", "2", "3"])
      for i in 2 ... 3 {
        try Data("FasdUAS sibling \(i)".utf8).write(to: fixture.home.appending(path: "\(i).scpt"))
        let address = ConfigurationWriter.WorkflowAddress(
          configurationID: "config",
          groupID: "scripts",
          workflowID: "w\(i)"
        )
        let sibling = try #require(InlineShellApproval.keyboardReview(
          in: fixture.document,
          at: fixture.location,
          workflow: address,
          commandID: "s\(i)"
        ))
        #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).isEmpty)
        if i == 3, scenario == "family partial" { return }
        try InlineShellApproval.approve(sibling, at: fixture.location)
        siblings.append(sibling)
      }
      #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).count == 3)
    }
    let receipt = try #require(InlineShellApproval
      .approvedKeyboardReviews(in: fixture.document, at: fixture.location)["compiled"])
    if scenario == "family revoked" {
      let preview = try #require(InlineShellApproval.keyboardRevocationPreview(
        siblings[0], in: fixture.document, at: fixture.location,
      ))
      #expect(preview.affectedRoutes.map { $0.prefix { $0 != ":" } } == ["compiled", "w3"])
      #expect(InlineShellApproval.isApproved(receipt, at: fixture.location))
      try InlineShellApproval.revoke(siblings[0], at: fixture.location)
    }
    if scenario ==
      "family changed" { try Data("FasdUAS changed".utf8).write(to: fixture.home.appending(path: "3.scpt")) }
    if family && scenario != "family" {
      #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).isEmpty)
      #expect(!InlineShellApproval.isApproved(receipt, at: fixture.location))
    }
    var calls = 0
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, makeScriptDispatcher: {
      if scenario == "late change" { try? Data("FasdUAS changed".utf8).write(to: file) }
      var routes = Self.fakeRoutes()
      routes.reviewedAppleScriptFile = { snapshot in
        #expect(snapshot.bytes == bytes)
        calls += 1
        return nil
      }
      return .init(routes: routes)
    }, secureInput: { scenario == "secure" }, openEditor: { Issue.record("Unexpected editor") })
    runner.loadConfiguration(fixture.document)
    defer { runner.stop() }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    if scenario == "revoked" { try InlineShellApproval.revoke(review, at: fixture.location) }
    if scenario == "changed" { try Data("FasdUAS changed".utf8).write(to: file) }
    if !["scoped", "shared", "family"].contains(scenario) {
      let task = Task { try? await runner.run("compiled", origin: origin, keyboardShell: (fixture.location, receipt)) }
      if scenario == "cancel" { task.cancel() }
      #expect(await task.value != .succeeded)
      #expect(calls == 0)
      return
    }
    let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: fixture.document,
      activeModeID: nil,
      shellLocation: fixture.location,
      canRunShell: { true },
      runShell: { id, _, token in
        do { #expect(try await runner.run(id, origin: origin, keyboardShell: (fixture.location, token)) == .succeeded) }
        catch { Issue.record(error) }
      },
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected ordinary dispatch") }
    )
    for key in try #require(receipt.binding?.keys) {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while calls == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == 1)
  }
  #endif

  private static func fakeRoutes() -> ScriptCommandDispatcher.Routes {
    .init(
      appleScriptInline: { _, _ in Issue.record("Unexpected inline script"); return nil },
      appleScriptFile: { _, _ in Issue.record("Reopened script path"); return nil },
      jxaInline: { _ in Issue.record("Unexpected JXA"); return nil },
      shellInline: { _ in Issue.record("Unexpected shell"); return nil },
      shellFile: { _ in Issue.record("Unexpected file"); return nil }, clearAppleScriptCache: {},
    )
  }

  private struct Recorder: Sendable {
    private let recorded = OSAllocatedUnfairLock(initialState: [String]())
    var effects: [String] { recorded.withLock { $0 } }
    func record(_ effect: String) { recorded.withLock { $0.append(effect) } }
    func clear() { recorded.withLock { $0.removeAll() } }
  }

  private final class Fixture {
    static let firstSource = #"printf '%s' "$FILEPATH""#
    static let secondSource = "printf second"
    static let destination = "https://example.invalid/mixed"

    let home: URL
    let location: ConfigurationLocation
    let document: ConfigurationDocument

    @MainActor init(
      keyboardBundle: String? = nil,
      shared: Bool = false,
      repeatEnabled: Bool = false,
      owner: Bool = true,
      family: String? = nil,
      firstSource: String = Fixture.firstSource
    ) async throws {
      let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
      defer { free(path) }
      home = URL(filePath: String(cString: path)).appending(path: UUID().uuidString)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      let legacy = home.appending(path: "v3.json")
      let first = try Self.script(id: "first", source: firstSource)
      let open = #"{"openCommand":{"path":"\#(Self.destination)","meta":{"id":"open","name":"Open","enabled":true}}}"#
      let second = try Self.script(id: "second", source: Self.secondSource)
      let rule = shared ? "" : keyboardBundle.map { #""rule":{"allowedBundleIdentifiers":["\#($0)"]},"# } ?? ""
      let prefix = #"{"key":"Space","modifiers":["fn"]},{"key":"f"},"#
      let branch = prefix + #"{"key":"j"}"#
      let keys = shared ? branch + (family == nil ? "" : #",{"key":"1"}"#) : #"{"key":"g","modifiers":["^","~","@"]}"#
      let siblings = family == nil ? "" : (2 ... 3)
        .map { [home] i in
          let leaf = family == "family duplicate" ? 2 : i
          let timing = family == "family repeat" && i == 3 ? #""allowRepeat":true,"# : ""
          return #"""
          {"id":"w\#(i)","name":"Sibling","execution":"concurrent",\#
          "trigger":{"keyboardShortcuts":{\#(timing)"shortcuts":[\#(branch),{"key":"\#(leaf)"}]}},
          "commands":[{"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},\#
          "source":{"path":{"_0":"\#(home.path)/\#(i).scpt"}},"meta":{"id":"s\#(i)","enabled":true,\#
          "name":"Fixture"}}}]},
          """#
        }
        .joined()
      let repeats = repeatEnabled ? #""allowRepeat":true,"# : ""
      let trigger = keyboardBundle == nil
        ? ""
        : #""execution":"concurrent","trigger":{"keyboardShortcuts":{\#(repeats)"shortcuts":[\#(keys)]}},"#
      let folder = shared && owner ?
        #"""
        {"id":"owner","name":"Folder","commands":[{"openCommand":{"path":"\#(home.path)","meta":{"id":"openFolder",\#
        "name":"Folder","enabled":true}}}],"trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix){"key":"a"}]}}},
        """# :
        ""
      let group = keyboardBundle == nil
        ? ","
        : #"]},{"id":"scripts","name":"Scripts",\#(rule)"workflows":[\#(folder)\#(siblings)"#
      try Data(#"""
      [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Mixed","workflows":[
        {"id":"mixed","name":"Mixed","commands":[\#(first),\#(open),\#(second)]}\#(group)
        {"id":"compiled","name":"Compiled",\#(trigger)"commands":[{"scriptCommand":{"kind":{"appleScript":{"variant":\#
      {"regular":{}}}},"source":{"path":{"_0":"\#(home.path)/fixture.scpt"}},"meta":{"id":"file","enabled":true,\#
      "name":"Fixture"}}}]}
      ]}]}]
      """#.utf8).write(to: legacy)

      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      if shared, owner {
        var file = try #require(preview.document.file)
        try file.importOriginalKeyboardTriggers(in: "scripts", layout: .current())
        file.requiresActivationReview = false
        document = try ConfigurationReader.parse(file.encoded())
        try document.source.write(to: location.url)
      } else {
        document = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
      }
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func review(commandID: String) throws -> InlineShellApproval.Review {
      try #require(InlineShellApproval.review(
        in: document, at: location,
        workflow: .init(configurationID: "config", groupID: "group", workflowID: "mixed"),
        commandID: commandID,
      ))
    }

    private static func script(id: String, source: String) throws -> String {
      let encodedSource = try String(decoding: JSONEncoder().encode(["inline": ["_0": source]]), as: UTF8.self)
      return #"""
      {"scriptCommand":{"kind":"sh","source":\#(encodedSource),"meta":{"id":"\#(id)","name":"Shell","enabled":true}}}
      """#
    }
  }
}
