import Commands
import Configuration
import Foundation
@testable import ServiceApp

enum XcodeChainFixture {
  typealias Sim = XcodeChainSimulation

  static func run(_ workflow: ConfigurationDocument.Workflow, expected: [String], fault: String) -> (Bool, [String]) {
    let origin = Sim.Destination(
      bundleID: "com.apple.dt.Xcode",
      window: .init(id: 10, pid: 100, launchDate: Date(timeIntervalSince1970: 10)),
      element: UUID(),
      generation: UUID(),
      systemFocusedPID: 100
    )
    var state = Sim.State(destination: origin, windows: [10])
    var trace = [String]()
    let commit = UUID(), comment = UUID()
    let expectedPane = UUID(), expectedChoice = UUID()
    let point = CGPoint(x: 120, y: 75)
    func control(_ value: String, container: UUID) -> Sim.Control {
      .init(
        id: UUID(),
        owner: state.destination,
        container: container,
        role: value == "General" ? .staticText : .button,
        property: value == "General" ? .value : value == "Comment" ? .title : .description,
        value: value,
        pressable: value != "General",
        position: value == "General" ? point : nil
      )
    }
    if expected.first == "Settings…" {
      if fault != "missingPane" { state.expectedResults[workflow.commands[1].id] = expectedPane }
      state.expectedResults[workflow.commands[2].id] = expectedChoice
    } else {
      let review = UUID()
      state.repository = .init(
        repository: UUID(),
        worktree: UUID(),
        branch: UUID(),
        review: review,
        head: UUID(),
        comments: [UUID()],
        approved: false,
        amend: false
      )
      state.controls = expected.reversed().map { control($0, container: review) }
      if fault == "duplicate" { state.controls.append(control(expected[0], container: review)) }
      if fault == "wrongReview" { state.controls[0].container = UUID() }
      if fault == "wrongProperty" { state.controls[0].property = .title }
      if expected.first == "Commit" {
        state.expectedResults[workflow.commands[0].id] = commit
        if fault != "missingResult" { state.expectedResults[workflow.commands[1].id] = comment }
      }
    }
    let original = state
    var hits = 0
    let completed = Sim.simulate(workflow, observe: { state }, hit: { location in
      hits += 1
      if hits == 2, fault == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
      return location == point ? state.controls.first?.id : nil
    }, perform: { effect in
      switch effect {
      case let .open(token, path):
        trace.append(path.last!)
        state.destination.window = origin.window.replacingWindow(with: 11)
        state.destination.element = UUID()
        state.windows.insert(11)
        state.settings = .init(openedBy: fault == "unrelated" ? UUID() : token, pane: UUID(), choice: UUID())
        state.controls = [control("General", container: state.destination.element)]
        if fault == "extraWindow" { state.windows.insert(12) }
      case let .clickText(button, location):
        guard location == point, hits == 2, button.value == "General" else { return false }

        trace.append(button.value)
        state.settings?.selector = button.id
        if fault != "samePane" { state.settings?.pane = fault == "unrelatedPane" ? UUID() : expectedPane }
        let pane = state.settings!.pane
        state.controls = [control(expected[2], container: fault == "otherPane" ? UUID() : pane)]
        if fault != "lookalike" { state.controls[0].id = expectedChoice }
        if fault == "replacedEvidence" { state.expectedResults[workflow.commands[2].id] = UUID() }
        if fault == "alias" {
          var other = control("Other", container: pane)
          other.id = expectedChoice
          state.controls.append(other)
        }
        if fault == "duplicate" { state.controls.append(control(expected[2], container: pane)) }
      case let .press(button):
        trace.append(button.value)
        switch button.value {
        case "AppearanceLight", "AppearanceDark":
          state.settings?.choice = fault == "wrongChoice" ? UUID() : button.id
          if fault != "missingClose" { state.closeTarget = fault == "otherClose" ? origin : state.destination }
          if fault == "staleClose" { state.closeTarget?.element = UUID() }
          if fault == "reusedWindow" { state.destination.element = UUID() }
        case "Commit": state.repository?.head = fault == "otherCommit" ? UUID() : commit
        case "Comment": state.repository?.comments.insert(fault == "otherComment" ? UUID() : comment)
        case "Approve": state.repository?.approved = fault != "notApproved"
        case "Amend": state.repository?.amend = fault != "notAmended"
        default: return false
        }
      case let .close(destination, key):
        guard destination == state.destination, key.label == "w", key.modifiers == [.command] else { return false }

        trace.append("close")
        if fault != "stillOpen" { state = original }
      }
      if fault == "revision" { state.destination.generation = UUID() }
      if fault == "focus" { state.destination.systemFocusedPID += 1 }
      if fault == "sheet" { state.sheet = true }
      if fault == "branch" { state.repository?.branch = UUID() }
      if fault == "worktree" { state.repository?.worktree = UUID() }
      if fault == "repository" { state.repository?.repository = UUID() }
      if fault == "review" { state.repository?.review = UUID() }
      return fault != "rejected"
    })
    return (completed, trace)
  }
}
