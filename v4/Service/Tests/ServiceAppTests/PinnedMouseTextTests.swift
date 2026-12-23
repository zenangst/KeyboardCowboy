import AppKit
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private func mouseTextDocument(_ lane: String, popup: Bool) async throws -> ConfigurationDocument {
  let prefix = popup ? #"""
  {"uiElementCommand":{"meta":{"id":"m","enabled":true,"name":""},"predicates":[
  {"id":"popup","kind":"popUpButton","compare":{"equals":{}},"properties":["identifier"],"value":"Selector"}]}}
  """# : #"""
  {"mouseCommand":{"kind":{"click":{"_0":{"focused":{"_0":{"leading":{}}}}}},
  "meta":{"id":"m","enabled":true,"name":"","delay":0}}},
  {"uiElementCommand":{"meta":{"id":"a","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],"value":" First "}]}}
  """#
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
  "id":"chain","name":"Chain","execution":"\#(lane)","commands":[
  \#(prefix),
  {"uiElementCommand":{"meta":{"id":"b","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],"value":"Second"}]}}
  ]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

@MainActor
@Test(arguments: ["serial", "concurrent", "popup"], [
  "success", "noPost", "noAX", "unknown", "clickMiss", "cancel", "window", "secure", "revoked", "textMiss", "focus",
])
func `mouse and static text stop on lost authority`(_ lane: String, _ scenario: String) async throws {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid()
  })
  let popup = lane == "popup"
  let execution = popup ? "concurrent" : lane
  let pending = try await mouseTextDocument(execution, popup: popup)
  let workflow = try #require(pending.configurations.first?.groups.first?.workflows.first)
  try #require(ConfigurationFile.isPinnedTextChain(workflow.commands))
  #expect(workflow.execution == execution && workflow.importedKeyboardRoute == nil)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let effects = MouseTextEffects(scenario: scenario, app: app, popup: popup)
  let runner = effects.runner()
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("chain") }
  runner.loadConfiguration(approved)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("chain", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
  }
  #expect(effects.events.isEmpty)
  if scenario == "success" {
    #expect(try await runner.run("chain") == .succeeded)
  } else {
    let failure: ServiceIPC.Failure = switch scenario {
    case "noPost", "noAX": .accessibilityRequired
    case "cancel": .runCancelled
    default: .workflowFailed
    }
    await #expect(throws: failure) { try await runner.run("chain") }
  }
  let counts = ["success": 3, "noPost": 0, "noAX": 0, "unknown": 0, "textMiss": 2, "focus": 2]
  let expected = popup ? ["Selector", "Second"] : ["m", " First ", "Second"]
  let count = popup && scenario == "focus" ? 1 : counts[scenario] ?? 1
  #expect(effects.events == Array(expected.prefix(count)))
}

@MainActor private final class MouseTextEffects {
  let scenario: String
  let app: NSRunningApplication
  let popup: Bool
  var events: [String] = []

  init(scenario: String, app: NSRunningApplication, popup: Bool) {
    self.scenario = scenario
    self.app = app
    self.popup = popup
  }

  func runner() -> ServiceRunner {
    ServiceRunner(
      frontmostApplication: { [self] in scenario == "focus" && events.count == (popup ? 1 : 2) ? nil : app },
      hasAccessibility: { [self] in scenario != "noAX" },
      canPost: { [self] in scenario != "noPost" && (scenario != "revoked" || events.isEmpty) },
      focusedButtonWindow: { [self] target in
        guard scenario != "unknown" else { return nil }

        let id: CGWindowID = scenario == "window" && !events.isEmpty ? 12 : 11
        return .init(id: id, pid: target.processIdentifier, launchDate: target.launchDate)
      },
      pinnedClick: { [self] click, target, window in
        #expect(window == 11 && target == app && click.kind == .click(.focused(.leading)))
        events.append(click.id)
        if scenario == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
        return scenario != "clickMiss"
      },
      pressButton: { [self] command, target, window, _ in
        if popup && events.isEmpty {
          #expect(target == app && window == 11 && command.role == .popUpButton && command.property == .identifier)
          events.append(command.value)
          if scenario == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
          return scenario != "clickMiss"
        }
        #expect(target == app && window == 11 && command.role == .staticText && command.property == .value)
        events.append(command.value)
        return scenario != "textMiss"
      },
      secureInput: { [self] in scenario == "secure" && !events.isEmpty },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
  }
}
