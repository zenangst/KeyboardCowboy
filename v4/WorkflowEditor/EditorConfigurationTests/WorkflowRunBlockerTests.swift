import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@Test(arguments: [false, true])
@MainActor func `Editor shows saved workflow run blockers before contacting the Service`(pending: Bool) async throws {
  let source = blockerFixture(pending: pending)
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  defer { try? FileManager.default.removeItem(at: home) }
  try source.write(to: location.url)
  let editor = EditorConfiguration()
  let observer = Task { await editor.watchConfiguration(at: location) }
  defer { observer.cancel() }

  let deadline = ContinuousClock.now + .seconds(3)
  while editor.document?.source != source, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(editor.document?.source == source)
  #expect(editor.workflowRunBlocker == nil)

  let cases: [(id: String, reason: String?)] = [
    ("valid", nil),
    ("disabled", "its group is disabled"),
    ("duplicate", "More than one saved workflow"),
    ("invalid", "unsupported or invalid"),
    ("context", "Use kc workflow run"),
    ("nested", "Use kc workflow run"),
    ("repeat", "Use its shortcut or kc workflow run"),
  ]
  for (id, approvedReason) in cases {
    editor.selectWorkflow(id)
    #expect(editor.selectedWorkflowID == id)
    if let reason = pending ? "Pending approval" : approvedReason {
      #expect(editor.workflowRunBlocker?.contains(reason) == true, "Expected \(id) to show \(reason)")
    } else {
      #expect(editor.workflowRunBlocker == nil)
    }
  }

  editor.selectGroup("disabled-group")
  editor.selectWorkflow("group-member")
  let groupReason = pending ? "Pending approval" : "its group is disabled"
  #expect(editor.workflowRunBlocker?.contains(groupReason) == true)

  observer.cancel()
  await observer.value
}

private func blockerFixture(pending: Bool) -> Data {
  Data(#"""
  {"schemaVersion":1,"requiresActivationReview":\#(pending),"configurations":[
    {"id":"config","name":"Config","groups":[
      {"id":"group","name":"Group","symbol":"","color":"","isEnabled":true,"workflows":[
        {"id":"valid","name":"Literal Open","isEnabled":true,"commands":[
          {"id":"open","name":"Open","content":{"open":{"_0":{"path":"https://example.com","meta":{"id":"open",\#
  "name":"Open","enabled":true}}}}}
        ]},
        {"id":"disabled","name":"Disabled","isEnabled":false,"commands":[]},
        {"id":"duplicate","name":"First","isEnabled":true,"commands":[]},
        {"id":"invalid","name":"Invalid","isEnabled":true,"keyboardActivation":{"keyCode":1,"modifiers":["control"]},\#
  "commands":[
          {"id":"bad","name":"Invalid","content":{"unsupported":{}}}
        ]},
        {"id":"context","name":"Open Pasteboard","isEnabled":true,"keyboardActivation":{"keyCode":2,\#
  "modifiers":["control"]},"commands":[
          {"id":"paste","name":"Open","content":{"open":{"_0":{"path":"$PASTEBOARD","meta":{"id":"paste",\#
  "name":"Open","enabled":true}}}}}
        ]},
        {"id":"nested","name":"Nested","isEnabled":true,"commands":[
          {"id":"call","name":"Call","content":{"runWorkflow":{"_0":{"workflowID":"context","meta":{"id":"call",\#
  "name":"Call","enabled":true}}}}}
        ]},
        {"id":"repeat","name":"Repeat","isEnabled":true,"keyboardActivation":{"keyCode":3,"modifiers":["control"]},\#
  "commands":[
          {"id":"repeat","name":"Repeat","content":{"repeatLastWorkflow":{"_0":{"id":"repeat","name":"Repeat",\#
  "enabled":true}}}}
        ]}
      ]},
      {"id":"disabled-group","name":"Disabled Group","symbol":"","color":"","isEnabled":false,"workflows":[
        {"id":"group-member","name":"Group Member","isEnabled":true,"commands":[]},
        {"id":"duplicate","name":"Second","isEnabled":true,"commands":[]}
      ]}
    ]}
  ]}
  """#.utf8)
}
