import Configuration
import Foundation
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
extension ServiceInlineShellTests {
  @Test func `named shell output cannot rewrite reviewed JXA or authorize its dispatch`() async throws {
    let fixture = try await Fixture()
    let source = "'$result'\r\n"
    let output = "e\u{301}\n$LAST_KEY $SELECTED_TEXT"
    let interpolated = ScriptInterpolation([
      .init(token: "$SELECTED_TEXT", value: "selection"),
      .init(token: "$result", value: output),
      .init(token: "$LAST_KEY", value: "key"),
    ]).apply(to: source)
    #expect(interpolated.utf8.elementsEqual("'e\u{301}\nkey $SELECTED_TEXT'\r\n".utf8))

    let legacy = fixture.home.appending(path: "named.json")
    try Data(#"""
    [{"id":"config","name":"C","groups":[{"id":"shells","name":"G","workflows":[
    {"id":"named","name":"Named","execution":"serial","commands":[
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf 'fixture'"}},
    "meta":{"id":"script","name":"Producer","enabled":true,"variableName":"result"}}}]}]}]}]
    """#.utf8).write(to: legacy)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "shells", workflowID: "named")
    let edit = try await ConfigurationWriter.prepareEdit(in: draft.document) { file in
      try file.setInlineJXA(at: address, commandID: nil, source: source)
      file.requiresActivationReview = false
    }
    fixture.document = edit.document
    try fixture.document.source.write(to: fixture.location.url)
    let id = try #require(fixture.document.configurations[0].groups[0].workflows[0].commands.last?.id)
    let effects = TestEffects()
    let runner = ServiceRunner(makeScriptDispatcher: {
      var routes = MixedScriptTests.fakeRoutes()
      routes.shellInline = { _ in effects.append("shell"); return output }
      routes.jxaInline = { actual in
        #expect(actual.utf8.elementsEqual(source.utf8))
        effects.append("jxa")
        return nil
      }
      return .init(routes: routes)
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)
    try InlineShellApproval.approve(fixture.review("named"), at: fixture.location)
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("named", cliLocation: fixture.location)
    }
    #expect(effects.values.isEmpty)
    try InlineShellApproval.approve(fixture.review("named", commandID: id), at: fixture.location)
    #expect(try await runner.run("named", cliLocation: fixture.location) == .succeeded)
    #expect(effects.values == ["shell", "jxa"])
  }

  @Test func `manual saved inline JXA requires consent and uses only the JXA route`() async throws {
    let fixture = try await Fixture()
    let source = "  return '$FILEPATH';\n"
    try await fixture.withInlineJXA(source)
    let commandID = try #require(fixture.document.configurations[0].groups[0].workflows[3].commands.last?.id)
    let effects = TestEffects()
    let runner = ServiceRunner(makeScriptDispatcher: {
      effects.append("dispatcher")
      return ScriptCommandDispatcher(routes: .init(
        appleScriptInline: { _, _ in Issue.record("Unexpected AppleScript route"); return nil },
        appleScriptFile: { _, _ in Issue.record("Unexpected AppleScript file route"); return nil },
        jxaInline: { actual in
          #expect(actual.utf8.elementsEqual(source.utf8))
          effects.append("jxa")
          return "jxa output"
        },
        shellInline: { _ in Issue.record("Unexpected shell route"); return nil },
        shellFile: { _ in Issue.record("Unexpected shell file route"); return nil },
        clearAppleScriptCache: { Issue.record("Unexpected cache clear") },
      ))
    }, runSavedSystemAction: { action, _ in
      effects.append(action.rawValue)
      return .invoked
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(fixture.document)

    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("effect", cliLocation: fixture.location)
    }
    #expect(effects.values.isEmpty)

    let review = try fixture.review("effect", commandID: commandID)
    #expect(review.isInlineJXA)
    try InlineShellApproval.approve(review, at: fixture.location)
    #expect(try await runner.run("effect", cliLocation: fixture.location) == .succeeded)
    #expect(effects.values == ["missionControl", "dispatcher", "jxa"])

    try InlineShellApproval.revoke(review, at: fixture.location)
    effects.clear()
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("effect", cliLocation: fixture.location)
    }
    #expect(effects.values.isEmpty)
  }
}

private final class TestEffects: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var values: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func append(_ value: String) {
    lock.lock()
    defer { lock.unlock() }
    storage.append(value)
  }

  func clear() {
    lock.lock()
    defer { lock.unlock() }
    storage.removeAll()
  }
}
