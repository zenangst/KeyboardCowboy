import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test func `Only an unmapped archive gets an unavailable trigger explanation`() throws {
  let archivedTrigger = #"{"application":[{"id":"trigger","contexts":["frontMost"]}]}"#
  let encoded = try JSONSerialization.data(withJSONObject: [
    "id": "companion", "name": "Companion", "isEnabled": true, "commands": [],
    "trigger": archivedTrigger,
    "applicationCompanionActivation": [
      "bundleIdentifier": "com.example.trigger", "contexts": ["frontMost"],
      "command": ["action": "open", "meta": ["id": "open", "name": "Open", "enabled": true], "application": [
        "bundleIdentifier": "com.example.target", "bundleName": "Target", "displayName": "Target",
        "path": "/Target.app",
      ], "modifiers": ["background", "hidden", "onlyIfNotRunning"]],
    ],
  ])
  var workflow = try JSONDecoder().decode(ConfigurationDocument.Workflow.self, from: encoded)
  #expect(DetailSplit.unavailableTriggerExplanation(for: workflow, applicationRouteID: "companion") == nil)
  #expect(DetailSplit.unavailableTriggerExplanation(for: workflow, applicationRouteID: nil) != nil)
  workflow.applicationCompanionActivation = nil
  let explanation = try #require(DetailSplit.unavailableTriggerExplanation(for: workflow, applicationRouteID: nil))

  #expect(explanation.contains("preserved"))
  #expect(explanation.contains("cannot start"))
  let roundTrip = try JSONDecoder().decode(ConfigurationDocument.Workflow.self, from: JSONEncoder().encode(workflow))
  #expect(roundTrip.trigger?.source == archivedTrigger)
}
