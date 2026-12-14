@testable import ScriptingFeature
import Testing

@Test func inlineShellPreservesQuotingSemicolonsAndNewlines() throws {
  let source = "/usr/bin/printf '%s' 'a;b'; printf '%s' '-two'\nprintf '%s' '-three'"
  let processes = try ShellScript.Builder(.production).build(source)
  #expect(processes.count == 1)
  #expect(try ShellScript.Executor(.production).execute(processes) == "a;b-two-three")
}

@Test @MainActor func reviewedContextValuesAreEnvironmentDataNotShellSource() async throws {
  let value = "/tmp/a file; $(printf injected); 'quoted'\nnext"
  let dispatcher = ScriptCommandDispatcher(.production)

  #expect(try await dispatcher.executeReviewedInlineShell(
    usesLegacyDirectShell: false, environment: ["FILEPATH": value],
  ) { "printf '%s' \"$FILEPATH\"" } == value)
}

@Test func nonexistentExecutableDoesNotDiscardFollowingShellCommand() throws {
  let source = "/definitely-not-a-real-executable-12345; printf '%s' 'continued'"
  let processes = try ShellScript.Builder(.production).build(source)
  #expect(processes.count == 1)
  #expect(try ShellScript.Executor(.production).execute(processes) == "continued")
}
