import Commands
@testable import Configuration
@testable import ServiceApp
import Testing

struct RenameSimulationTests {
  private func workflow(_ change: String = "") -> ConfigurationDocument.Workflow {
    let key = Command.KeyboardSequence.LayoutPlayback.Key(label: "r", modifiers: change == "side" ? [.rightControl, .option] : [.control, .option])
    let sequence = Command.KeyboardSequence(layoutPlayback: .init(keys: [key], iterations: change == "repeat" ? 2 : 1),
                                            meta: .init(delay: change == "delay" ? 999 : 1000))
    var action = Command.UIElement(role: change == "role" ? .button : .wildcard, property: change == "property" ? .title : .identifier,
                                   value: change == "identifier" ? "_NS:36" : "_NS:35", meta: .init())
    if change == "sidebar" { action.searchScope = .sidebar }
    return .init(id: "fixture", name: "", isEnabled: true, commands: [
      .init(id: "key", name: "", isEnabled: true, kind: nil, content: .keyboardSequence(sequence)),
      .init(id: "button", name: "", isEnabled: true, kind: nil, content: .uiElement(action)),
    ], execution: change == "mode" ? "concurrent" : "serial")
  }

  @Test(arguments: RenameFixture.faults)
  func `rename requires a fresh owned session and independent current permissions`(_ fault: String) {
    #expect(RenameFixture.check(workflow(), fault: fault))
  }

  @Test(arguments: ["side", "repeat", "delay", "role", "property", "identifier", "mode", "sidebar"])
  func `altered rename plans emit nothing`(_ change: String) {
    #expect(RenameFixture.check(workflow(change), fault: "invalid"))
  }
}
