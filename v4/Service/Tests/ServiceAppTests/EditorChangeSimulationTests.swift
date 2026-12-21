import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

struct EditorChangeSimulationTests {
  private typealias Sim = EditorChangeSimulation

  private func run(
    _ values: [String],
    top: Bool = false,
    serial: Bool = false,
    change: String = "",
  ) -> (Bool, [String]) {
    var line = makeEditorChangeSimulationLine()
    let workflow = makeEditorChangeSimulationWorkflow(top: top, serial: serial, values: values, change: change)
    if change == "wrap" { line.endCaret.origin.y += 20 }
    if change == "range" { line.selection.length = Int.max }
    if change == "focus" { line.systemFocusedPID += 1 }
    var hit = Sim.Hit(line: line, element: UUID(), point: CGPoint(x: 33, y: top ? 55 : 65))
    let items = makeEditorChangeSimulationItems(values: values)
    var menu: Sim.Menu?
    if change == "existing" { menu = .init(generation: UUID(), click: UUID(), owner: hit, items: items) }
    var trace = [String]()
    func perform(_ effect: Sim.Effect) -> Bool {
      switch effect {
      case let .click(id, owner):
        trace.append("click")
        menu = .init(generation: UUID(), click: id, owner: owner, items: items.reversed())
        changeLine(change, line: &line)
        changeMenu(change, menu: &menu, items: items)
        if change == "failed" { return false }
      case let .clickText(generation, item, point):
        #expect(generation == menu?.generation && point == item.position)
        trace.append(item.value)
        if change == "replaced" { menu?.generation = UUID() }
        if change == "closed" { menu = nil }
        if change == "edited" { line.revision = UUID() }
        if change == "rejected" { return false }
      }
      return true
    }
    let result = Sim.simulate(workflow, editor: (line: { line }, hit: { point in
      if let item = items.first(where: { $0.position == point }) {
        if change == "cancelled", item.value == values.last { withUnsafeCurrentTask { $0?.cancel() } }
        return .init(line: line, element: change == "occluded" ? UUID() : item.element, point: point)
      }
      #expect(point == hit.point)
      let current = hit
      if change == "hit" { hit.element = UUID() }
      return current
    }), menu: {
      let current = menu
      if change == "unstable" { menu?.items[0].element = UUID() }
      return current
    }, query: { value in
      if change == "incomplete" { return nil }
      return (menu?.items ?? []).filter { $0.role == .staticText && $0.value == value }
    }, perform: perform)
    return (result, trace)
  }

  private func changeLine(_ change: String, line: inout Sim.Line) {
    switch change {
    case "document": line.document = UUID()
    case "revision": line.revision = UUID()
    case "window": line.target = line.target.replacingWindow(with: 44)
    case "editor": line.editor = UUID()
    case "line": line.range.location += 1
    case "selection": line.selection.location += 1
    case "frame": line.frame.origin.x += 1
    default: break
    }
  }

  private func changeMenu(_ change: String, menu: inout Sim.Menu?, items: [Sim.Item]) {
    switch change {
    case "owner": menu?.owner.element = UUID()
    case "click": menu?.click = UUID()
    case "duplicate": menu?.items.append(items[0])
    case "disabled": menu?.items[1].enabled = false
    case "role": menu?.items[1].role = .button
    case "noPosition": menu?.items[1].position = nil
    case "missing": menu?.items.removeLast()
    case "empty": menu?.items = []
    default: break
    }
  }

  private func makeEditorChangeSimulationLine() -> EditorChangeSimulationTests.Sim.Line {
    let rect = CGRect(x: 80, y: 50, width: 30, height: 20)
    return Sim.Line(
      bundleID: "com.apple.dt.Xcode",
      systemFocusedPID: 100,
      target: .init(id: 42, pid: 100, launchDate: Date(timeIntervalSince1970: 10)),
      document: UUID(),
      revision: UUID(),
      editor: UUID(),
      range: NSRange(location: 10, length: 20),
      selection: NSRange(location: 12, length: 3),
      frame: CGRect(x: 20, y: 20, width: 300, height: 200),
      bounds: rect,
      startCaret: rect,
      endCaret: rect,
    )
  }

  private func makeEditorChangeSimulationWorkflow(
    top: Bool,
    serial: Bool,
    values: [String],
    change: String,
  ) -> ConfigurationDocument.Workflow {
    let mouse = Command.Mouse(kind: .click(.focused(top ? .topLeading : .leading)), meta: .init(delay: serial ? 0 : 50))
    var commands = [ConfigurationDocument.CommandRow(
      id: "click",
      name: "",
      isEnabled: true,
      kind: nil,
      content: .mouse(mouse),
    )]
    for value in values {
      var action = Command.UIElement(
        role: .staticText,
        property: change == "invalid" && value == values.last ? .title : .value,
        value: value,
        meta: .init(),
      )
      if change == "sidebar", value == values.last { action.searchScope = .sidebar }
      commands.append(.init(id: value, name: "", isEnabled: true, kind: nil, content: .uiElement(action)))
    }
    return ConfigurationDocument.Workflow(
      id: "row",
      name: "",
      isEnabled: true,
      commands: commands,
      execution: serial ? "serial" : "concurrent",
    )
  }

  private func makeEditorChangeSimulationItems(
    values: [String],
  ) -> [EditorChangeSimulation.Item] {
    values.enumerated().map { index, value in
      Sim.Item(
        element: UUID(),
        role: .staticText,
        value: value,
        enabled: true,
        pressable: false,
        position: CGPoint(x: 120, y: 80 + index * 20),
      )
    }
  }

  @Test func `both anchors preserve all saved actions in order`() {
    for (values, top, serial) in [
      (["discard"], false, false),
      (["show", "hide"], false, false),
      (["stage", "unstage"], true, true),
      (["unstage"], true, false),
    ] {
      let (done, trace) = run(values, top: top, serial: serial)
      #expect(done && trace == ["click"] + values)
    }
  }

  @Test(arguments: ["invalid", "sidebar", "wrap", "range", "focus", "hit", "existing"])
  func `unsafe source or unsupported tail prevents even the click`(_ change: String) {
    let (done, trace) = run(["first", "last"], change: change)
    #expect(!done && trace.isEmpty)
  }

  @Test(arguments: [
    "document",
    "revision",
    "window",
    "editor",
    "line",
    "selection",
    "frame",
    "owner",
    "click",
    "duplicate",
    "disabled",
    "noPosition",
    "occluded",
    "incomplete",
    "empty",
    "unstable",
    "failed"
  ])
  func `only a stable unique item in the resulting menu can be clicked`(_ change: String) {
    let (done, trace) = run(["first", "last"], change: change)
    #expect(!done && trace == ["click"])
  }

  @Test(arguments: ["closed", "missing", "role"])
  func `clean misses continue in saved order without requiring AXPress`(_ change: String) {
    let (done, trace) = run(["first", "last"], change: change)
    #expect(done && trace == ["click", change == "closed" ? "first" : "last"])
  }

  @Test func `cancellation during the second text hit prevents its click`() async {
    await Task {
      let (done, trace) = run(["first", "last"], change: "cancelled")
      #expect(!done && trace == ["click", "first"])
    }.value
  }

  @Test(arguments: ["replaced", "edited", "rejected"])
  func `an interrupted pair is never a complete alternative`(_ change: String) {
    let (done, trace) = run(["first", "last"], top: true, serial: true, change: change)
    #expect(!done && trace == ["click", "first"])
  }
}
