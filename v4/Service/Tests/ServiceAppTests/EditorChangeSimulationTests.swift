import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

struct EditorChangeSimulationTests {
  private typealias Sim = EditorChangeSimulation

  private func run(_ values: [String], top: Bool = false, serial: Bool = false, change: String = "") -> (Bool, [String]) {
    let rect = CGRect(x: 80, y: 50, width: 30, height: 20)
    var line = Sim.Line(bundleID: "com.apple.dt.Xcode", systemFocusedPID: 100,
                        target: .init(id: 42, pid: 100, launchDate: Date(timeIntervalSince1970: 10)),
                        document: UUID(), revision: UUID(), editor: UUID(),
                        range: NSRange(location: 10, length: 20), selection: NSRange(location: 12, length: 3),
                        frame: CGRect(x: 20, y: 20, width: 300, height: 200), bounds: rect, startCaret: rect, endCaret: rect)
    let mouse = Command.Mouse(kind: .click(.focused(top ? .topLeading : .leading)), meta: .init(delay: serial ? 0 : 50))
    var commands = [ConfigurationDocument.CommandRow(id: "click", name: "", isEnabled: true, kind: nil, content: .mouse(mouse))]
    for value in values {
      commands.append(.init(id: value, name: "", isEnabled: true, kind: nil, content: .uiElement(
        .init(role: .staticText, property: change == "invalid" && value == values.last ? .title : .value, value: value, meta: .init()),
      )))
    }
    let workflow = ConfigurationDocument.Workflow(id: "row", name: "", isEnabled: true, commands: commands,
                                                  execution: serial ? "serial" : "concurrent")
    if change == "wrap" { line.endCaret.origin.y += 20 }
    if change == "range" { line.selection.length = Int.max }
    if change == "focus" { line.systemFocusedPID += 1 }
    var hit = Sim.Hit(line: line, element: UUID(), point: CGPoint(x: 33, y: top ? 55 : 65))
    let items = values.map { Sim.Item(element: UUID(), role: .staticText, value: $0, enabled: true, pressable: true) }
    var menu: Sim.Menu?
    if change == "existing" { menu = .init(generation: UUID(), click: UUID(), owner: hit, items: items) }
    var trace = [String]()
    let result = Sim.simulate(workflow, line: { line }, hit: { point in
      #expect(point == hit.point)
      let current = hit
      if change == "hit" { hit.element = UUID() }
      return current
    }, menu: {
      let current = menu
      if change == "unstable" { menu?.items[0].element = UUID() }
      return current
    }, perform: { effect in
      switch effect {
      case let .click(id, owner):
        trace.append("click")
        menu = .init(generation: UUID(), click: id, owner: owner, items: items.reversed())
        switch change {
        case "document": line.document = UUID()
        case "revision": line.revision = UUID()
        case "window": line.target = line.target.replacingWindow(with: 44)
        case "editor": line.editor = UUID()
        case "line": line.range.location += 1
        case "selection": line.selection.location += 1
        case "frame": line.frame.origin.x += 1
        case "owner": menu?.owner.element = UUID()
        case "click": menu?.click = UUID()
        case "duplicate": menu?.items.append(items[0])
        case "disabled": menu?.items[1].enabled = false
        case "role": menu?.items[1].role = .button
        case "unpressable": menu?.items[1].pressable = false
        case "missing": menu?.items.removeLast()
        case "failed": return false
        default: break
        }
      case let .press(generation, item):
        #expect(generation == menu?.generation)
        trace.append(item.value)
        if change == "replaced" { menu?.generation = UUID() }
        if change == "closed" { menu = nil }
        if change == "edited" { line.revision = UUID() }
        if change == "rejected" { return false }
      }
      return true
    })
    return (result, trace)
  }

  @Test func `both anchors preserve all saved actions in order`() {
    for (values, top, serial) in [(["discard"], false, false), (["show", "hide"], false, false),
                                  (["stage", "unstage"], true, true), (["unstage"], true, false)]
    {
      let (done, trace) = run(values, top: top, serial: serial)
      #expect(done && trace == ["click"] + values)
    }
  }

  @Test(arguments: ["invalid", "wrap", "range", "focus", "hit", "existing"])
  func `unsafe source or unsupported tail prevents even the click`(_ change: String) {
    let (done, trace) = run(["first", "last"], change: change)
    #expect(!done && trace.isEmpty)
  }

  @Test(arguments: ["document", "revision", "window", "editor", "line", "selection", "frame", "owner", "click",
                    "duplicate", "disabled", "role", "unpressable", "missing", "unstable", "failed"])
  func `only a stable unique item in the resulting menu can be pressed`(_ change: String) {
    let (done, trace) = run(["first", "last"], change: change)
    #expect(!done && trace == ["click"])
  }

  @Test(arguments: ["closed", "replaced", "edited", "rejected"])
  func `an interrupted pair is never a complete alternative`(_ change: String) {
    let (done, trace) = run(["first", "last"], top: true, serial: true, change: change)
    #expect(!done && trace == ["click", "first"])
  }
}
