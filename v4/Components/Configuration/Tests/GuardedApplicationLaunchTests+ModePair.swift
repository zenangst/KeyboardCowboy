import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test(arguments: [
  "active",
  "peek",
  "nativePeek",
  "inactive",
  "staleDesktop",
  "staleMode",
  "first",
  "second",
  "failedTap",
  "launch",
  "timeout",
  "missing",
  "changedKey",
  "submit",
])
@MainActor func `mode pair never falls back after a partial press`(_ scenario: String) async throws {
  typealias App = GuardedApplicationLaunch
  let peek = scenario == "peek" || scenario == "nativePeek"
  var workflow = try await modeWorkflow(peek ? "peek" : scenario)
  if scenario == "nativePeek" {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    workflow.commands[2] = try #require(workflow.guardedPeek(at: 2, layout: layout))
  }
  let generation = UUID()
  var active = scenario.hasPrefix("stale") ? UUID() : generation
  let enabled = !["inactive", "staleDesktop"].contains(scenario)
  var events: [String] = []
  var running: [App.Process] = []
  let result = try await App.dispatch(
    (workflow, .current()),
    press: .init(enabled: enabled, generation: generation, current: { $0 == enabled ? active : nil },
                 deadline: .now + .seconds(5)),
    inventory: .init(registrations: { modeRegistrations($0, scenario: scenario) }, running: { _ in running }),
    tap: { _ in
      events.append("tap")
      if scenario == (events.count == 1 ? "first" : "second") { active = UUID() }
      return scenario != "failedTap"
    }, launchAndWait: { path, foreground, _ in
      #expect(foreground == !peek)
      let name = path.deletingPathExtension().lastPathComponent
      events.append(name)
      if scenario == "launch" { active = UUID() }
      if scenario == "timeout" { return nil }
      let process = App.Process(
        pid: Int32(events.count),
        launched: Date(),
        identifier: "example.\(name)",
        wrapper: path,
        executable: path.appendingPathComponent("Contents/MacOS/App"),
      )
      running.append(process)
      return process
    },
  )
  #expect(result == (scenario == "active" || peek ? .completed : scenario == "inactive" ? .desktop : .stopped))
  let expected: [String] = switch scenario {
  case "active": ["tap", "tap", "One", "Two", "Three"]
  case "peek", "nativePeek": ["tap", "tap", "One"]
  case "first", "failedTap": ["tap"]
  case "second": ["tap", "tap"]
  case "launch", "timeout": ["tap", "tap", "One"]
  default: []
  }
  #expect(events == expected)
}

@MainActor @Test func `guarded background Peek preserves its exact launch plan without becoming an ordinary Peek`()
  async throws {
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  var workflow = try await modeWorkflow("peek")
  let prior = try #require(GuardedApplicationLaunch.plan(workflow, layout: layout))
  let row = try #require(workflow.guardedPeek(at: 2, layout: layout))
  #expect(row.legacyPayload == nil && row.editableApplicationCommand == nil)
  #expect(row.id == workflow.commands[2].id && row.name == workflow.commands[2].name)
  #expect(row.isEnabled == workflow.commands[2].isEnabled)
  var native = workflow
  native.commands[2] = row
  let plan = try #require(GuardedApplicationLaunch.plan(native, layout: layout))
  #expect(plan.key == prior.key && plan.apps == prior.apps)
  #expect(plan.apps.first?.action == .peek && plan.apps.first?.modifiers == [.background, .onlyIfNotRunning])
  native.commands = [row]
  #expect(native.keyboardPeek == nil && !native.needsConsumingPeekShortcut)
  workflow.reviewedOriginalKeyCode = 1
  #expect(workflow.guardedPeek(at: 2, layout: layout) == nil)
  workflow.reviewedOriginalKeyCode = nil
  let source = try #require(workflow.commands[2].legacyPayload?.source)
  for extra in [#""future":true,"#, #""action":"open",""#] {
    workflow.commands[2].legacyPayload = LegacyJSON(source.replacingOccurrences(
      of: #""action":"peek""#, with: extra + #""action":"peek""#,
    ))
    #expect(workflow.guardedPeek(at: 2, layout: layout) == nil)
  }
}

@MainActor private func modeWorkflow(_ scenario: String) async throws -> ConfigurationDocument.Workflow {
  func key(_ id: String, _ label: String) -> String {
    #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"keyboardShortcuts":[{"key":"\#(label)","modifiers":["$","^","~",\#
    "@"]}],"iterations":1}}},"meta":{"id":"\#(id)","name":"","enabled":true}}}
    """#
  }
  let label = scenario == "submit" ? "↩" : "2"
  let apps = (scenario == "peek" ? ["One"] : ["One", "Two", "Three"]).map { name in
    let action = scenario == "peek" ? "peek" : "open"
    let options = scenario == "peek" ? #""background","onlyIfNotRunning""# : #""onlyIfNotRunning""#
    return #"""
    {"applicationCommand":{"action":"\#(action)","application":{"bundleIdentifier":"example.\#(name)",\#
    "bundleName":"\#(name)","displayName":"\#(name)","path":"/Applications/\#(name).app"},"meta":{"id":"\#(name)",\#
    "name":"","enabled":true},"modifiers":[\#(options)]}}
    """#
  }
  let rows = [key("a", label), key("b", scenario == "changedKey" ? "3" : label)] + apps
  let source = #"""
  [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group","workflows":[{"id":"w","name":"Workflow",\#
  "execution":"serial","commands":[\#(rows.joined(separator: ","))]}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  return try #require(imported.document.file?.configurations[0].groups[0].workflows[0])
}

private func modeRegistrations(_ id: String, scenario: String) -> [GuardedApplicationLaunch.Registration] {
  if scenario == "missing", id == "example.Three" { return [] }
  let path = URL(
    fileURLWithPath: "/Applications/\(id.dropFirst(8)).app",
    isDirectory: true,
  )
  return [.init(
    url: path,
    info: ["CFBundleIdentifier": id],
    executable: path.appendingPathComponent("Contents/MacOS/App"),
  )]
}
