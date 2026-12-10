import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
struct LegacyResizeSequenceTests {
  @Test func `legacy resize chains stay unbound and keep every manual step in order`() async throws {
    let commands = ["top", "leading", "trailing", "bottom"].enumerated().map { index, direction in
      """
      {"windowManagementCommand":{"animationDuration":0,
        "kind":{"decreaseSize":{"by":\(index + 20),"direction":"\(direction)","constrainedToScreen":true}},
        "meta":{"id":"step-\(index)","enabled":true,"name":"Shrink","delay":\(index)}}}
      """
    }
    let source = """
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[{
      "id":"resize","name":"Resize","commands":[\(commands.joined(separator: ","))]
    }]}]}]
    """
    var file = try ConfigurationFile(configurations: ConfigurationReader.parse(Data(source.utf8)).configurations)
    let trigger = #"{"keyboardShortcuts":{"shortcuts":[{"key":"y","modifiers":["^","fn"]}],"allowRepeat":false}}"#
    file.configurations[0].groups[0].workflows[0].trigger = LegacyJSON(trigger)
    file.configurations[0].groups[0].workflows[0].execution = "concurrent"
    for index in commands.indices {
      file.configurations[0].groups[0].workflows[0].commands[index].legacyPayload = LegacyJSON(commands[index])
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: .current())
    file.requiresActivationReview = false
    let document = try ConfigurationReader.parse(file.encoded())
    let active = try #require(document.file)
    let row = try active.workflowForRun("resize")
    #expect(row.importedKeyboardRoute == nil)
    #expect(try KeyboardActivation.importedSession(file: active, layout: .current()) == nil)
    #expect(active.keyboardActivations().isEmpty)
    #expect(active.keyboardSequenceActivations().isEmpty)
    #expect(row.execution == "concurrent")
    #expect(row.trigger?.source == trigger)
    let delays = row.commands.compactMap { row -> Double? in
      guard case let .windowManagement(command) = row.content else { return nil }

      return command.meta.delay
    }
    #expect(delays == [0, 1, 2, 3])

    var dispatched: [Command.WindowManagement.Kind] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, hasAccessibility: { true }, recordAction: { action in
      guard case let .management(kind) = action else { Issue.record("Unexpected non-resize action"); return }

      dispatched.append(kind)
    }, openEditor: { Issue.record("Unexpected editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(document)
    #expect(try await runner.run("resize") == .succeeded)
    #expect(dispatched == [
      .decreaseSize(by: 20, direction: .top, constrainedToScreen: true),
      .decreaseSize(by: 21, direction: .leading, constrainedToScreen: true),
      .decreaseSize(by: 22, direction: .trailing, constrainedToScreen: true),
      .decreaseSize(by: 23, direction: .bottom, constrainedToScreen: true),
    ])
  }
}
