import Commands
@testable import Configuration
import Foundation
import Testing

@Test(arguments: ["eligible", "extraDisabled", "passthrough", "mode", "sequence", "extraStep", "disabled", "invalidTarget", "self"])
func peekOnlyResolvesAsOneEnabledStepOnAnExplicitConsumingChord(variant: String) throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "../../../Scripts/Fixtures/SavedAppActivationWorkflow.json")
  var file = try #require(ConfigurationReader.load(from: fixture).file)
  var workflow = file.configurations[0].groups[0].workflows[0]
  workflow.applicationActivationBundleID = "com.example.source"

  let target = switch variant {
  case "invalidTarget": "$target"
  case "self": ConfigurationFile.serviceBundleIdentifier
  default: "com.apple.calculator"
  }
  let command = Command.Application(action: .peek, application: .init(
    bundleIdentifier: target, bundleName: "Calculator", path: "/System/Applications/Calculator.app",
  ))
  func row(_ command: Command.Application) throws -> ConfigurationDocument.CommandRow {
    let payload = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
    return try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data("""
    {"id":"step","name":"Step","content":{"application":{"_0":\(payload)}}}
    """.utf8))
  }
  var peek = command
  if variant == "disabled" { peek.meta.isEnabled = false }
  workflow.commands = [try row(peek)]
  switch variant {
  case "passthrough": workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.command])
  case "mode":
    workflow.keyboardActivation = nil
    workflow.keyboardModeActivation = .init(keyCode: 12, modifiers: [.command], modeID: "layout", consumesInput: true)
  case "sequence":
    workflow.keyboardActivation = nil
    workflow.keyboardSequenceActivation = .init(chords: [
      .init(keyCode: 12, modifiers: [.command]), .init(keyCode: 1, modifiers: []),
    ])
  case "extraStep", "extraDisabled":
    var extra = command
    extra.action = .open
    extra.meta.isEnabled = variant == "extraStep"
    workflow.commands.append(try row(extra))
  default: break
  }
  file.configurations[0].groups[0].workflows = [workflow]

  let routes = file.keyboardActivations(activeModeID: "layout")
  if variant == "eligible" || variant == "extraDisabled" {
    #expect(routes.first?.peek?.application.bundleIdentifier == target)
    #expect(file.activationReview().keyboardActivations.first?.peek?.action == .peek)
  } else {
    #expect(routes.isEmpty)
  }
  #expect(file.keyboardSequenceActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
  #expect(file.activationReview().runnableWorkflows.isEmpty)

  if variant == "eligible" {
    let nestedFixture = fixture.deletingLastPathComponent().appending(path: "SavedNestedWorkflow.json")
    var nested = try #require(ConfigurationReader.load(from: nestedFixture).file)
    var workflows = nested.configurations[0].groups[0].workflows
    workflows[0].keyboardActivation = workflow.keyboardActivation
    workflows[1].commands = workflow.commands
    nested.configurations[0].groups[0].workflows = workflows
    #expect(nested.keyboardActivations().isEmpty)
    #expect(nested.activationReview().runnableWorkflows.isEmpty)
  }
}
