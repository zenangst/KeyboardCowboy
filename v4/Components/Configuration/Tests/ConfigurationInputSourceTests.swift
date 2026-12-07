import Configuration
import Foundation
import Testing

@Test func `saved input source runs manually before keyboard sequence`() throws {
  let document = try ConfigurationReader.parse(Data(#"""
  {
    "schemaVersion":1,"requiresActivationReview":false,
    "configurations":[{"id":"config","name":"Config","groups":[{
      "id":"group","name":"Group","symbol":"folder","color":"#000","isEnabled":true,
      "workflows":[{
        "id":"workflow","name":"Workflow","isEnabled":true,
        "applicationActivationBundleID":"com.example.target",
        "keyboardActivation":{"keyCode":12,"modifiers":["control"]},
        "commands":[
          {"id":"source","name":"Input source","content":{"inputSource":{"_0":{
            "inputSourceID":"com.example.Layout:en-US","meta":{"id":"source","name":"Input source","enabled":true}
          }}}},
          {"id":"keys","name":"Keys","content":{"keyboardSequence":{"_0":{
            "keys":[{"keyCode":12,"modifiers":[]}],"meta":{"id":"keys","name":"Keys","enabled":true}
          }}}}
        ]
      }]
    }]}]
  }
  """#.utf8))
  var file = try #require(document.file)
  let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
  guard case let .steps(steps) = file.executionSupport(for: workflow), steps.count == 2,
        case let .inputSource(source) = steps[0], case .keyboardSequence = steps[1]
  else {
    Issue.record("Expected input source selection before keyboard playback")
    return
  }

  #expect(source.inputSourceID == "com.example.Layout:en-US")
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["workflow"])

  file.configurations[0].groups[0].workflows[0].commands.removeLast()
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["workflow"])
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
}
