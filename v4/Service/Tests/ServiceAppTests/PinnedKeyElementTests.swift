import AppKit
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private func keyElementDocument() async throws -> ConfigurationDocument {
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
  "id":"chain","name":"Chain","execution":"serial","commands":[
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["^"]}]}}},
  "meta":{"id":"key","enabled":true,"name":"","delay":1}}},
  {"uiElementCommand":{"meta":{"id":"press","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"*","compare":{"equals":{}},"properties":["identifier"],"value":" exact "}]}}
  ]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

@MainActor
@Test(arguments: ["success", "noPost", "noAX", "unknown", "miss", "cancel", "window", "secure", "revoked", "focus"])
func `single key pins the identifier press to its original window`(_ scenario: String) async throws {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid()
  })
  let pending = try await keyElementDocument()
  let workflow = try #require(pending.configurations.first?.groups.first?.workflows.first)
  try #require(ConfigurationFile.isKeyElementChain(workflow.commands))
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var events: [String] = []
  let runner = ServiceRunner(
    frontmostApplication: { scenario == "focus" && !events.isEmpty ? nil : app },
    hasAccessibility: { scenario != "noAX" },
    canPost: { scenario != "noPost" && (scenario != "revoked" || events.isEmpty) },
    focusedButtonWindow: { target in
      guard scenario != "unknown" else { return nil }

      let id: CGWindowID = scenario == "window" && !events.isEmpty ? 12 : 11
      return .init(id: id, pid: target.processIdentifier, launchDate: target.launchDate)
    },
    pressButton: { command, target, window, _ in
      #expect(target == app && window == 11 && command.role == .wildcard && command.property == .identifier)
      events.append(command.value)
      return true
    },
    secureInput: { scenario == "secure" && !events.isEmpty },
    postKeyboardSequence: { sequence, _, target in
      #expect(target == app && sequence.meta.delay == 1)
      events.append(sequence.id)
      if scenario == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
      return scenario != "miss"
    },
    openEditor: { Issue.record("Unexpected editor launch") },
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
    #expect(events == ["key", " exact "])
  } else {
    let failure: ServiceIPC.Failure = switch scenario {
    case "noPost", "noAX": .accessibilityRequired
    case "cancel": .runCancelled
    default: .workflowFailed
    }
    await #expect(throws: failure) { try await runner.run("chain") }
    #expect(events == (["noPost", "noAX", "unknown"].contains(scenario) ? [] : ["key"]))
  }
}
