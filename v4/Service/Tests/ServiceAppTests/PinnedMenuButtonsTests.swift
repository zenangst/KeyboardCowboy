import AppKit
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private func menuButtonsDocument() async throws -> ConfigurationDocument {
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
  "id":"chain","name":"Chain","execution":"serial","commands":[
  {"menuBarCommand":{"meta":{"id":"m","enabled":true,"name":""},"tokens":[{"menuItem":{"name":"View"}}]}},
  {"uiElementCommand":{"meta":{"id":"a","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"button","compare":{"equals":{}},"properties":["title"],"value":"First"}]}},
  {"uiElementCommand":{"meta":{"id":"b","enabled":true,"name":""},"predicates":[
  {"id":"q","kind":"button","compare":{"equals":{}},"properties":["title"],"value":"Second"}]}}
  ]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

@MainActor
@Test(arguments: ["success", "unknown", "menuMiss", "newWindow", "secure", "firstMiss", "focusLost", "secondMiss"])
func `manual menu presses require the same window for every effect`(_ scenario: String) async throws {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid()
  })
  let pending = try await menuButtonsDocument()
  #expect(pending.configurations[0].groups[0].workflows[0].commands.allSatisfy { $0.legacyPayload == nil })
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var events: [String] = []
  var window: CGWindowID = 11
  var secure = false
  var focused = true
  let runner = ServiceRunner(
    frontmostApplication: { focused ? app : nil }, hasAccessibility: { true },
    focusedButtonWindow: { target in
      scenario == "unknown" ? nil : .init(id: window, pid: target.processIdentifier, launchDate: target.launchDate)
    },
    pressButton: { command, target, expected, _ in
      #expect(target == app && expected == 11)
      events.append(command.id)
      if scenario == "focusLost" { focused = false }
      return scenario != (command.id == "a" ? "firstMiss" : "secondMiss")
    },
    pickOriginalMenuBar: { command, target in
      #expect(target == app)
      events.append(command.meta.id)
      if scenario == "newWindow" { window = 12 }
      if scenario == "secure" { secure = true }
      return scenario != "menuMiss"
    },
    secureInput: { secure }, openEditor: { Issue.record("Unexpected editor launch") },
  )
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("chain") }
  runner.loadConfiguration(approved)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("chain", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
  }
  #expect(events.isEmpty)
  if scenario == "success" {
    #expect(try await runner.run("chain") == .succeeded)
  } else {
    await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("chain") }
  }
  let expected = ["unknown": 0, "menuMiss": 1, "newWindow": 1, "secure": 1, "firstMiss": 2, "focusLost": 2]
  #expect(events == Array(["m", "a", "b"].prefix(expected[scenario] ?? 3)))
}
