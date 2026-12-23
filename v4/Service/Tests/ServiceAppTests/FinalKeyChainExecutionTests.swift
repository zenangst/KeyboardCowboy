import AppKit
import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

private func finalKeyChainFixture(_ kind: String, label: String) async throws -> ConfigurationDocument {
  let mouse = #"""
  {"mouseCommand":{"kind":{"click":{"_0":{"focused":{"_0":{"center":{}}}}}},
  "meta":{"id":"mouse","enabled":true,"name":""}}}
  """#
  let physical = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"↩"}]}}},
  "meta":{"id":"physical","enabled":true,"name":""}}}
  """#
  let menu = #"""
  {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":""},"tokens":[{"menuItem":{"name":"View"}}]}},
  {"uiElementCommand":{"meta":{"id":"text","enabled":true,"name":""},"predicates":[
  {"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],"value":"Text"}]}}
  """#
  let selection = kind == "selection"
  let prefix = switch kind {
  case "menu": menu
  case "selection": #"""
    {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},
    "source":{"path":{"_0":"/missing/inert.scpt"}},"meta":{"id":"file","enabled":false,"name":""}}},
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":""},"tokens":[{"menuItem":{"name":"View"}}]}},
    {"uiElementCommand":{"meta":{"id":"opener","enabled":true,"name":""},"predicates":[
    {"id":"p1","kind":"button","compare":{"equals":{}},"properties":["title"],"value":"Open"}]}},
    {"uiElementCommand":{"meta":{"id":"popup","enabled":true,"name":""},"predicates":[
    {"id":"p2","kind":"popUpButton","compare":{"equals":{}},"properties":["identifier"],"value":"popup-id"}]}}
    """#
  case "keyboard": physical + "," + mouse
  default: mouse
  }
  let suffix = selection ? #"""
  ,{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf inert"}},
  "meta":{"id":"shell","enabled":false,"name":""}}}
  """# : ""
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[{
  "id":"chain","name":"Chain","execution":"\#(selection || kind == "menu" ? "serial" : "concurrent")","commands":[
  \#(prefix),
  {"uiElementCommand":{"meta":{"id":"button","enabled":true,"name":""},"predicates":[
  {"id":"b","kind":"\#(selection ? "*" : "button")","compare":{"equals":{}},
  "properties":["\#(selection ? "title" : "description")"],"value":"Continue"}]}},
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)"}]}}},
  "meta":{"id":"final","enabled":true,"name":""}}}\#(suffix)
  ]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}

@MainActor
@Test(arguments: ["mouse", "keyboard", "menu", "selection"], [
  "success", "unresolved", "noPost", "noAX", "cancel", "window", "secure", "focus", "miss", "revoked", "finalMiss",
  "relaunch", "earlyWindow",
])
func `manual final key chains pin every step`(_ kind: String, _ scenario: String) async throws {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid()
  })
  let pending = try await finalKeyChainFixture(kind, label: scenario == "unresolved" ? "🫧" : "a")
  let workflow = try #require(pending.configurations.first?.groups.first?.workflows.first)
  try #require(ConfigurationFile.isPinnedUIChain(workflow.commands))
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let transport = FinalKeyEffects()
  let runner = transport.runner(app, scenario: scenario)
  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("chain") }
  runner.loadConfiguration(approved)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("chain", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
  }
  #expect(transport.effects.isEmpty)
  if scenario == "success" {
    #expect(try await runner.run("chain") == .succeeded)
  } else {
    let failure: ServiceIPC.Failure = switch scenario {
    case "noAX", "noPost": .accessibilityRequired
    case "cancel": .runCancelled
    default: .workflowFailed
    }
    await #expect(throws: failure) { try await runner.run("chain") }
  }
  let expected = workflow.commands.filter(\.isEffectivelyEnabled).map(\.id)
  let count = switch scenario {
  case "noAX", "noPost", "unresolved": 0
  case "earlyWindow": 1
  case "success", "finalMiss": expected.count
  default: expected.count - 1
  }
  #expect(transport.effects == Array(expected.prefix(count)))
}

@MainActor private final class FinalKeyEffects {
  var effects: [String] = []
  var pressed: Bool { effects.last == "button" }

  func runner(_ app: NSRunningApplication, scenario: String) -> ServiceRunner {
    ServiceRunner(
      frontmostApplication: { [self] in scenario == "focus" && pressed ? nil : app },
      hasAccessibility: { scenario != "noAX" },
      canPost: { [self] in scenario != "noPost" && !(scenario == "revoked" && pressed) },
      focusedButtonWindow: { [self] target in
        let changed = (scenario == "window" && pressed) || (scenario == "earlyWindow" && !effects.isEmpty)
        let date = scenario == "relaunch" && pressed ? target.launchDate?.addingTimeInterval(1) : target.launchDate
        return .init(id: changed ? 12 : 11, pid: target.processIdentifier, launchDate: date)
      },
      pinnedClick: { [self] _, target, window in
        #expect(target == app && window == 11)
        effects.append("mouse")
        return true
      },
      pressButton: { [self] command, target, window, _ in
        #expect(target == app && window == 11)
        effects.append(command.id)
        if scenario == "cancel", pressed { withUnsafeCurrentTask { $0?.cancel() } }
        return scenario != "miss" || !pressed
      },
      pickOriginalMenuBar: { [self] _, target in
        #expect(target == app)
        effects.append("menu")
        return true
      },
      secureInput: { [self] in scenario == "secure" && pressed },
      postKeyboardSequence: { [self] sequence, _, target in
        #expect(target == app && (sequence.layoutPlayback != nil) == (sequence.id == "final"))
        effects.append(sequence.id)
        return scenario != "finalMiss" || sequence.id != "final"
      },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
  }
}
