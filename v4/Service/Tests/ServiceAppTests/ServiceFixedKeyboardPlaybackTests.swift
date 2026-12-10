import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test func `approved fixed key playback does not wake a dormant consuming chord`() async throws {
  let document = try ConfigurationReader.parse(Data(#"""
  {"schemaVersion":1,"requiresActivationReview":false,"configurations":[{"id":"config","name":"Example","groups":[
    {"id":"group","name":"Keys","symbol":"keyboard","color":"#000","isEnabled":true,"workflows":[
      {"id":"keys","name":"Send a key","isEnabled":true,
       "keyboardActivation":{"keyCode":12,"modifiers":["control"],"consumesInput":true},
       "commands":[{"id":"step","name":"Send a key","isEnabled":true,"kind":"keyboardSequence",
         "content":{"keyboardSequence":{"_0":{"keys":[{"keyCode":0,"modifiers":[]}],
           "meta":{"id":"step","name":"Send a key","enabled":true}}}}}]}
    ]}
  ]}]}
  """#.utf8))
  let file = try #require(document.file)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["keys"])
  #expect(file.keyboardActivations().isEmpty)

  let runner = ServiceRunner(openEditor: { Issue.record("Unexpected Editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(document)
  let origins: [WorkflowRuntime.Origin] = [
    .keyboardTrigger(processIdentifier: -1),
    .applicationTrigger(bundleIdentifier: "com.example.Nonexistent", context: "activated"),
  ]
  for origin in origins {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("keys", origin: origin) }
  }
}
