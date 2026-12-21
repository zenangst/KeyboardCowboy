import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

struct PlayerInteractionSimulationTests {
  private typealias Sim = PlayerInteractionSimulation

  func workflow() -> ConfigurationDocument.Workflow {
    let contents: [ConfigurationDocument.CommandRow.Content] = [
      .uiElement(.init(role: .wildcard, property: .description, value: "Player", meta: .init())),
      .mouse(.init(kind: .click(.focused(.topLeading)))),
      .mouse(.init(kind: .rightClick(.focused(.topLeading)))),
      .mouse(.init(kind: .rightClick(.focused(.topLeading)))),
      .uiElement(.init(role: .wildcard, property: .title, value: "Enter", meta: .init())),
      .uiElement(.init(role: .wildcard, property: .title, value: "Exit", meta: .init())),
    ]
    let rows = contents.enumerated().map { ConfigurationDocument.CommandRow(
      id: String($0.offset),
      name: "",
      isEnabled: true,
      kind: nil,
      content: $0.element,
    ) }
    return .init(id: "player", name: "", isEnabled: true, commands: rows, execution: "serial")
  }

  private func check(_ workflow: ConfigurationDocument.Workflow, fault: String, expected: [String], success: Bool) {
    guard case let .uiElement(source) = workflow.commands[0].content,
          case let .uiElement(a) = workflow.commands[4].content,
          case let .uiElement(b) = workflow.commands[5].content else { Issue.record("Invalid fixture"); return }

    let simulation = Scenario(fault: fault, enter: a.value, exit: b.value)
    let done = Sim.simulate(workflow, observe: { description in
      #expect(description == source.value)
      return simulation.state
    }, focusedHit: simulation.focusedHit, query: simulation.query, perform: simulation.perform)
    #expect(done == success)
    #expect(simulation.trace == expected)
    if success || fault == "miss" {
      #expect(simulation.hits == 6)
      #expect(simulation.reads == [a.value, a.value, b.value, b.value])
    }
  }

  private final class Scenario {
    let fault: String
    let enter, exit: String
    let player = Sim.Player(
      window: .init(id: 1, pid: 42, launchDate: Date(timeIntervalSince1970: 10)),
      document: UUID(),
      element: UUID(),
      frame: CGRect(x: 100, y: 200, width: 640, height: 360),
    )
    var state: Sim.State
    var trace = [String](), reads = [String]()
    var hits = 0
    let firstID = UUID(), itemID = UUID()
    init(fault: String, enter: String, exit: String) {
      self.fault = fault
      self.enter = enter
      self.exit = exit
      state = Sim.State(focusedPID: 42, players: [player])
      if fault == "ambiguous" { state.players.append(player) }
    }

    func focusedHit(_ point: CGPoint) -> Sim.Player? {
      #expect(point == CGPoint(x: 105, y: 205))
      hits += 1
      if fault == "cancelled", hits == 6 { withUnsafeCurrentTask { $0?.cancel() } }
      if fault == "hit", hits == 6 { return nil }
      if fault == "moved", hits == 4 { state.players[0].frame.origin.x += 1 }
      return player
    }

    func query(_ title: String) -> [Sim.Item]? {
      reads.append(title)
      if fault == "incomplete" { return nil }
      if fault == "exitIncomplete", reads.count == 4 { return nil }
      if fault == "exitFocus", title == exit { state.focusedPID += 1 }
      if fault == "exitOnly" && title == enter || fault == "miss" { return [] }
      guard var menu = state.menu else { return [] }

      if fault == "foreignItem" || (fault == "exitOwner" && title == exit) { menu.owner.element = UUID() }
      let item = Sim.Item(
        element: fault == "unstable" ? UUID() : itemID,
        menu: menu,
        title: title,
        enabled: fault != "disabled",
        pressable: fault != "unpressable",
      )
      return fault == "duplicate" || (fault == "exitDuplicate" && reads.count == 4) ? [item, item] : [item]
    }

    func perform(_ effect: Sim.Effect) -> Bool {
      switch effect {
      case let .focus(target):
        #expect(target == player)
        trace.append("focus")
        if fault == "document" { state.players[0].document = UUID() }
      case let .click(token, target, point, right):
        #expect(target == player && point == CGPoint(x: 105, y: 205))
        trace.append(right ? "right" : "left")
        return click(token, right: right)
      case let .press(item):
        trace.append(item.title == enter ? "enter" : "exit")
        if fault == "dismissed" { state.menu = nil }
        if fault == "replacement" { state.menu?.generation = UUID() }
        if fault == "lost" { state.players.removeAll() }
        if fault == "failedPress" { return false }
      }
      return true
    }

    private func click(_ token: UUID, right: Bool) -> Bool {
      if !right {
        if fault == "focus" { state.focusedPID += 1 }
        if fault == "relaunch" { state.players[0].window = .init(id: 1, pid: 42, launchDate: .distantFuture) }
        return true
      }
      let previous = state.menu
      state.menu = .init(
        generation: previous == nil || fault == "reused" ? firstID : UUID(),
        click: token,
        owner: player,
      )
      if fault == "staleClick", let previous { state.menu?.click = previous.click }
      if fault == "foreignMenu" { state.menu?.owner.document = UUID() }
      if fault == "rejected" { return false }
      return true
    }
  }

  static let scenarios = [
    "both",
    "exitOnly",
    "dismissed",
    "miss",
    "ambiguous",
    "document",
    "focus",
    "relaunch",
    "moved",
    "hit",
    "foreignMenu",
    "rejected",
    "reused",
    "staleClick",
    "duplicate",
    "incomplete",
    "unstable",
    "foreignItem",
    "disabled",
    "unpressable",
    "replacement",
    "lost",
    "failedPress",
    "exitIncomplete",
    "exitFocus",
    "exitOwner",
    "exitDuplicate",
  ]

  @Test(arguments: scenarios)
  func `player clicks and ordered queries share one owner`(_ fault: String) {
    check(workflow(), fault: fault)
  }

  @Test func `cancellation during the last hit test prevents the second right click`() async {
    await Task {
      check(workflow(), fault: "cancelled", expected: ["focus", "left", "right"], success: false)
    }.value
  }

  func check(_ workflow: ConfigurationDocument.Workflow, fault: String) {
    let clicks = ["focus", "left", "right", "right"]
    let expected = switch fault {
    case "ambiguous": [String]()
    case "document": ["focus"]
    case "focus", "relaunch", "moved": ["focus", "left"]
    case "hit", "foreignMenu", "rejected": ["focus", "left", "right"]
    case "both": clicks + ["enter", "exit"]
    case "exitOnly": clicks + ["exit"]
    case "dismissed", "replacement", "lost", "failedPress", "exitIncomplete", "exitFocus", "exitOwner",
         "exitDuplicate": clicks + ["enter"]
    default: clicks
    }
    check(workflow, fault: fault, expected: expected, success: ["both", "exitOnly", "dismissed"].contains(fault))
  }

  @Test(arguments: ["concurrent", "order", "duplicate", "disabled", "extra", "opaque"])
  func `invalid player plans do not start`(_ fault: String) {
    var plan = workflow()
    switch fault {
    case "concurrent": plan.execution = "concurrent"
    case "order": plan.commands.swapAt(1, 2)
    case "duplicate": plan.commands[3] = plan.commands[2]
    case "disabled": plan.isEnabled = false
    case "extra": plan.commands.append(plan.commands[0])
    default: plan.commands[5] = .init(id: "5", name: "", isEnabled: true, kind: nil, content: .unsupported)
    }
    #expect(!Sim.simulate(
      plan,
      observe: { _ in Issue.record("Unexpected lookup"); return nil },
      focusedHit: { _ in nil },
      query: { _ in nil },
      perform: { _ in false },
    ))
  }
}
