import Configuration
import Foundation
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
struct ServiceInlineShellTests {
  @Test(arguments: [
    Fixture.source, Fixture.directSource, Fixture.explicitPath, "/usr/bin/printf 'a;b'; /usr/bin/printf second",
    #"printf '%s' "$FILEPATH_SUFFIX""#, #"printf '%s' '$FILEPATH'"#, #"printf '%s' \$FILEPATH "\$FILEPATH""#,
    "cat <<'EOF'\n$FILEPATH\nEOF",
    "cat <\\\n<'EOF'\n$FILEPATH\nEOF",
    "cat <<-\\\n  'EOF'\n\t$FILEPATH\n\tEOF",
    "cat <<EOF\nok\nE\\\nOF\necho '$FILEPATH'",
    "printf '%s' $FILE\\\nPATH_SUFFIX \"$FILE\\\nPATH_SUFFIX\"",
    #"echo "`printf '%s' '$FILEPATH'`""#,
  ])
  func `only the saved CLI route runs exact approved inline source and it does not record Repeat Last`(
    literal: String,
  ) async throws {
    let pathSource = literal == Fixture.explicitPath
    let fixture = try await Fixture(source: literal, pathSource: pathSource)
    let expected = try fixture.review("child").source
    var dispatches = 0
    let runner = ServiceRunner(makeScriptDispatcher: {
      dispatches += 1
      return Self.shellDispatcher { source in
        #expect(literal != Fixture.directSource && !pathSource)
        #expect(source.utf8.elementsEqual(expected.utf8))
        return nil
      } legacyDirect: { source in
        #expect(literal == Fixture.directSource)
        #expect(source.utf8.elementsEqual(expected.utf8))
        return nil
      } reviewedShellFile: { arguments in
        #expect(pathSource)
        #expect(arguments == [expected])
        return nil
      }
    }, captureContext: { _, _ in
      Issue.record("Unrelated shell identifiers must not request private context")
      return [:]
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    try await verifyServiceInlineShell(fixture: fixture, runner: runner)
    #expect(dispatches == 0)
    #expect(try await runner.run("child", cliLocation: fixture.location) == .succeeded)
    #expect(try await runner.run("repeat", cliLocation: fixture.location) == .noOp)
    #expect(dispatches == 1)
  }

  private func verifyServiceInlineShell(
    fixture: ServiceInlineShellTests.Fixture,
    runner: ServiceRunner,
  ) async throws {
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("child", cliLocation: fixture.location)
    }
    try InlineShellApproval.approve(fixture.review("child"), at: fixture.location)

    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("child") }
    let override = try ConfigurationLocation.resolve(in: ["--configuration", fixture.location.url.path])
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("child", cliLocation: override)
    }
    await #expect(throws: ServiceIPC.Failure.editorWorkflowRequiresExternalContext) {
      try await runner.run("child", editorSnapshot: (
        fixture.location, fixture.location.snapshotDigest(for: fixture.document.source),
      ))
    }
    let automaticOrigins: [WorkflowRuntime.Origin] = [
      .keyboardTrigger(processIdentifier: 1),
      .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
    ]
    for origin in automaticOrigins {
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run("child", origin: origin, cliLocation: fixture.location)
      }
    }
  }

  @Test func `preflight checks all enabled shells against their owner before any effect`() async throws {
    let fixture = try await Fixture()
    var effects: [String] = []
    let runner = ServiceRunner(makeScriptDispatcher: {
      effects.append("shell")
      return Self.shellDispatcher { source in
        #expect(source.utf8.elementsEqual(Fixture.source.utf8))
        return nil
      }
    }, runSavedSystemAction: { action, _ in
      effects.append(action.rawValue)
      return .invoked
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    try InlineShellApproval.approve(fixture.review("alternate"), at: fixture.location)
    let second = try fixture.review("effect", commandID: "second")
    try InlineShellApproval.approve(second, at: fixture.location)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("effect", cliLocation: fixture.location)
    }
    #expect(effects.isEmpty)

    try InlineShellApproval.approve(fixture.review("effect"), at: fixture.location)
    try InlineShellApproval.revoke(second, at: fixture.location)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("effect", cliLocation: fixture.location)
    }
    #expect(effects.isEmpty)

    try InlineShellApproval.approve(second, at: fixture.location)
    try fixture.changeSavedBytes()
    await #expect(throws: ServiceIPC.Failure.staleConfiguration) {
      try await runner.run("effect", cliLocation: fixture.location)
    }
    #expect(effects.isEmpty)

    try fixture.document.source.write(to: fixture.location.url, options: .atomic)
    #expect(try await runner.run("effect", cliLocation: fixture.location) == .succeeded)
    #expect(effects == ["missionControl", "shell", "shell"])
  }

  @Test func `a called workflow with inline shell is rejected before the parent has an effect`() async throws {
    let fixture = try await Fixture()
    let runner = ServiceRunner(makeScriptDispatcher: {
      Issue.record("Unexpected script dispatch")
      return Self.shellDispatcher { _ in nil }
    }, runSavedSystemAction: { _, _ in
      Issue.record("Unexpected effect before rejecting the child")
      return .invoked
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    try InlineShellApproval.approve(fixture.review("child"), at: fixture.location)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("parent", cliLocation: fixture.location)
    }
  }

  @Test(arguments: [
    ServiceIPC.Failure.staleConfiguration, .inlineShellApprovalRequired, .runCancelled, .workflowFailed,
  ])
  func `launch revalidates bytes and consent and never retries`(failure: ServiceIPC.Failure) async throws {
    let fixture = try await Fixture()
    let review = try fixture.review("child")
    try InlineShellApproval.approve(review, at: fixture.location)
    var dispatches = 0
    let runner = ServiceRunner(makeScriptDispatcher: {
      dispatches += 1
      #expect(throws: Never.self) {
        if failure == .staleConfiguration { try fixture.changeSavedBytes() }
        if failure == .inlineShellApprovalRequired { try InlineShellApproval.revoke(review, at: fixture.location) }
      }
      if failure == .runCancelled { withUnsafeCurrentTask { $0?.cancel() } }
      return Self.shellDispatcher { _ in
        #expect(failure == .workflowFailed)
        throw CocoaError(.executableLoad)
      }
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    await #expect(throws: failure) { try await runner.run("child", cliLocation: fixture.location) }
    #expect(dispatches == 1)
  }

  static func shellDispatcher(
    _ inline: @escaping @Sendable (String) throws -> String?,
    legacyDirect: (@Sendable (String) throws -> String?)? = nil,
    reviewedShellFile: @escaping @Sendable ([String]) throws -> String? = { _ in
      Issue.record("Unexpected executable-file route"); return nil
    },
  ) -> ScriptCommandDispatcher {
    ScriptCommandDispatcher(routes: .init(
      appleScriptInline: { _, _ in Issue.record("Unexpected AppleScript route"); return nil },
      appleScriptFile: { _, _ in Issue.record("Unexpected AppleScript file route"); return nil },
      jxaInline: { _ in Issue.record("Unexpected JXA route"); return nil },
      shellInline: inline,
      shellFile: { _ in Issue.record("Unexpected shell file route"); return nil },
      clearAppleScriptCache: { Issue.record("Unexpected cache clear") },
      legacyDirectShellInline: legacyDirect,
      reviewedShellFile: reviewedShellFile,
    ))
  }
}

extension ServiceInlineShellTests {
  final class Fixture {
    static let source = "  printf '%s\\n' \"$literal-é\"\n"
    static let directSource = "/nonexistent/fixture-script"
    static let explicitPath = "/nonexistent/fixture script"

    let home: URL
    let location: ConfigurationLocation
    var document: ConfigurationDocument

    init(source: String = Fixture.source, pathSource: Bool = false, keyboard: Bool = false) async throws {
      let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
      defer { free(temporary) }
      home = URL(filePath: String(cString: temporary)).appending(path: UUID().uuidString)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      let legacy = home.appending(path: "v3.json")
      let encoded = try JSONEncoder().encode([pathSource ? "path" : "inline": ["_0": source]])
      let sourceJSON = try #require(String(data: encoded, encoding: .utf8))
      let trigger = keyboard ? #"""
      "execution":"serial",
      "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"j","modifiers":["fn"]}]}},
      """# : ""
      try Data(#"""
      [{"id":"config","name":"Fixture","groups":[{"id":"shells","name":"Shells","workflows":[
        {"id":"child","name":"Child",\#(trigger)"commands":[
          {"scriptCommand":{"kind":"sh","source":\#(sourceJSON),"meta":{"id":"script","name":"Shell","enabled":true}}},
          {"scriptCommand":{"kind":"sh","source":\#(sourceJSON),"meta":{"id":"disabled","name":"Disabled",\#
      "enabled":false}}}
        ]},
        {"id":"alternate","name":"Alternate","commands":[
          {"scriptCommand":{"kind":"sh","source":\#(sourceJSON),"meta":{"id":"script","name":"Shell","enabled":true}}}
        ]},
        {"id":"repeat","name":"Repeat","commands":[
          {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat","name":"Repeat","enabled":true}}}
        ]},
        {"id":"effect","name":"Effect","commands":[
          {"systemCommand":{"kind":"missionControl","meta":{"id":"system","name":"Mission Control","enabled":true}}},
          {"scriptCommand":{"kind":"sh","source":\#(sourceJSON),"meta":{"id":"script","name":"First","enabled":true}}},
          {"scriptCommand":{"kind":"sh","source":\#(sourceJSON),"meta":{"id":"second","name":"Second","enabled":true}}}
        ]}
      ]}]}]
      """#.utf8).write(to: legacy)
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      let imported = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
      document = imported
      guard !keyboard else { return }

      try await addNestedWorkflow()
    }

    private func addNestedWorkflow() async throws {
      let nestedFixture = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../../Scripts/Fixtures/SavedNestedWorkflow.json")
        .standardizedFileURL
      let nested = try ConfigurationReader.load(from: nestedFixture)
      let edit = try await ConfigurationWriter.prepareEdit(in: document) { file in
        var configuration = nested.configurations[0]
        var parent = configuration.groups[0].workflows[0]
        let preceding = file.configurations[0].groups[0].workflows[3].commands[0]
        parent.commands = [preceding, parent.commands[0]]
        configuration.groups[0].workflows = [parent]
        file.configurations.append(configuration)
      }
      try ConfigurationWriter.save(edit, at: location)
      document = edit.document
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func review(_ workflowID: String, commandID: String = "script") throws -> InlineShellApproval.Review {
      try #require(InlineShellApproval.review(
        in: document, at: location,
        workflow: .init(configurationID: "config", groupID: "shells", workflowID: workflowID), commandID: commandID,
      ))
    }

    func withInlineJXA(_ source: String) async throws {
      let edit = try await ConfigurationWriter.prepareEdit(in: document) { file in
        file.configurations[0].groups[0].workflows[3].commands.removeLast(2)
        try file.setInlineJXA(
          at: .init(configurationID: "config", groupID: "shells", workflowID: "effect"),
          commandID: nil, source: source,
        )
        file.requiresActivationReview = false
      }
      try ConfigurationWriter.save(edit, at: location)
      document = edit.document
    }

    func changeSavedBytes() throws {
      try (document.source + Data([0x0A])).write(to: location.url, options: .atomic)
    }
  }
}
