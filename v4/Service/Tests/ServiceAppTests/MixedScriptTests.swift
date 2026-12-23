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
    "https://example.invalid/file",
  ])
  func `explicit working directory open passes one literal URL to the saved handler or nothing`(
    _ document: String,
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
      modeHost: .installedFixture("org.example.terminal", path: "/Applications/Fixture.app"),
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
}

extension MixedScriptTests {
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
    "returnInterrupted",
  ])
  func `compiled handoff requires continuous observed generations and a separate current chain receipt`(
    _ scenario: String,
  ) async throws {
    let fixture = try await Fixture()
    let trace = try Handoff(scenario: scenario, home: fixture.home)
    let result = try await trace.run()
    let expected: [String] = switch scenario {
    case "singleGrant", "manual", "missingDate", "staleOrigin": []
    case "launchFailed", "otherBundle", "wrongGeneration", "interruptedLaunch", "changedBytes",
         "changedPath": ["launch"]
    case "success", "returnFailed", "returnInterrupted": ["launch", "script", "return"]
    default: ["launch", "script"]
    }
    #expect(trace.effects == expected)
    #expect(result == (scenario == "success"))
  }

  @MainActor private final class Handoff {
    typealias History = PreviousWindowFocus.ApplicationHistory
    let scenario: String
    let source: History.Entry
    let target: History.Entry
    let other: History.Entry
    let restarted: History.Entry
    let file, copy: URL
    let bytes = Data("FasdUAS inert".utf8)
    var observed = History()
    var front: History.Entry
    var effects: [String] = []
    let chain = UUID(), single = UUID(), manual = UUID()
    init(scenario: String, home: URL) throws {
      self.scenario = scenario
      source = History.Entry(
        bundleID: "fixture.source",
        pid: 10,
        launchDate: scenario == "missingDate" ? nil : .distantPast,
      )
      target = History.Entry(bundleID: "fixture.target", pid: 20, launchDate: .distantPast)
      other = History.Entry(bundleID: "fixture.other", pid: 30, launchDate: .distantPast)
      restarted = History.Entry(bundleID: target.bundleID, pid: target.pid, launchDate: .distantFuture)
      file = home.appending(path: "inert.scpt")
      copy = home.appending(path: "copy.scpt")
      try bytes.write(to: file)
      try bytes.write(to: copy)
      observed.record(source)
      front = source
    }

    func run() async throws -> Bool {
      let before = observed
      if scenario == "staleOrigin" { observed.record(other); observed.record(source) }
      return try await before.runCompiledHandoff(
        from: source,
        to: target.bundleID,
        effects: .init(
          history: { [self] in observed },
          frontmost: { [self] in front },
          running: { [self] entry in !(scenario == "originExited" && entry == source && effects.count == 2) },
          chainGeneration: chain,
          authorizedChain: authorization,
          launch: launch,
          execute: execute,
          restore: { [self] from, to in
            #expect(from == target && to == source)
            effects.append("return")
            if scenario == "returnInterrupted" { observed.record(other) }
            front = source
            observed.record(source)
            return scenario != "returnFailed"
          },
        ),
      )
    }

    func authorization() throws -> (UUID, AppleScript.CompiledFileSnapshot)? {
      if scenario == "revoked", effects.count == 2 { return nil }
      let generation = switch scenario {
      case "singleGrant": single
      case "manual": manual
      case "reapproved" where effects.count == 2: UUID()
      default: chain
      }
      let path = scenario == "changedPath" && !effects.isEmpty ? copy : file
      return try (generation, AppleScript.CompiledFileSnapshot(at: path.path))
    }

    func launch() throws -> History.Entry? {
      effects.append("launch")
      if scenario == "launchFailed" { return nil }
      if scenario == "interruptedLaunch" { observed.record(other); observed.record(source) }
      if scenario == "changedBytes" { try Data("FasdUAS changed".utf8).write(to: file) }
      front = scenario == "otherBundle" ? other : target
      observed.record(front)
      return scenario == "wrongGeneration" ? restarted : front
    }

    func execute(_ script: AppleScript.CompiledFileSnapshot) throws -> Bool {
      #expect(script.bytes == bytes && script.path == file.path)
      effects.append("script")
      if scenario == "otherApp" { front = other; observed.record(other) }
      if scenario == "restoredPair" { observed.record(other); observed.record(source); observed.record(target) }
      if scenario == "relaunch" { observed.record(restarted); observed.record(target) }
      if scenario == "changedAfterScript" { try Data("FasdUAS changed".utf8).write(to: file) }
      observed.record(front)
      return scenario != "scriptFailed"
    }
  }
}

extension MixedScriptTests {
  @Test(arguments: ["selection", "pasteboard", "directory", "directoryAndSelection"])
  func `mixed shell review never grants disclosure or keyboard execution through a document variable`(
    _ scenario: String,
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
    let rows = try file.workflow(at: address).commands
    #expect(rows.map(\.isEffectivelyEnabled) == (directory ? [true, true] : [true, true, true, false]))
    #expect(rows.filter { $0.legacyPayload != nil }.map(\.id) == (directory || scenario == "selection" ? [] : ["s"]))
    #expect(rows[1].editableMenuBarCommand != nil && (directory || rows.last?.isNativeKeyboardOutput == true))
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
    firstSource: String,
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
    try await verifyShellApprovalOrder(
      fixture: fixture,
      recorder: recorder,
      documentAvailable: documentAvailable,
      runner: runner,
    )
  }

  private func verifyShellApprovalOrder(
    fixture: MixedScriptTests.Fixture,
    recorder: MixedScriptTests.Recorder,
    documentAvailable: OSAllocatedUnfairLock<Bool>,
    runner: ServiceRunner,
  ) async throws {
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
      configurationID: "config", groupID: "group", workflowID: "compiled",
    )
    let token = try #require(InlineShellApproval.review(
      in: fixture.document, at: fixture.location, workflow: address, commandID: "file",
    ))
    #expect(InlineShellApproval.keyboardReview(
      in: fixture.document, at: fixture.location, workflow: address, commandID: "file",
    ) == nil)
    try await verifyCompiledConsent(fixture, token: token, bytes: bytes, file: file)
  }

  private func verifyCompiledConsent(
    _ fixture: Fixture, token: InlineShellApproval.Review, bytes: Data, file: URL,
  ) async throws {
    let domain = "CompiledConsent.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let preferences = ServicePreferences(defaults: defaults, domain: domain)
    var calls = 0
    let runner = ServiceRunner(appleScriptConsent: { preferences.appleScriptHostApproved }, makeScriptDispatcher: {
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
    for enabled in [false, true, false] {
      preferences.setAppleScriptHostApproved(enabled)
      #expect(InlineShellApproval.isApproved(token, at: fixture.location))
      if enabled {
        #expect(try await runner.run("compiled", cliLocation: fixture.location) == .succeeded)
      } else {
        await #expect(throws: ServiceIPC.Failure.appleScriptHostApprovalRequired) {
          try await runner.run("compiled", cliLocation: fixture.location)
        }
      }
    }
    preferences.setAppleScriptHostApproved(true)
    try Data("FasdUAS replacement".utf8).write(to: file, options: .atomic)
    #expect(InlineShellApproval.approvedSource(for: token, at: fixture.location) == nil)
    #expect(throws: InlineShellApproval.Failure.self) { try InlineShellApproval.approve(token, at: fixture.location) }
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("compiled", cliLocation: fixture.location)
    }
    #expect(calls == 1)
  }
}
