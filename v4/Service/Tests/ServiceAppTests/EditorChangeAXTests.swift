@testable import AccessibilitySystem
import ApplicationServices
import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

private typealias TestAX = AccessibilitySystem
private typealias Sim = EditorChangeSimulation

private final class EditorTransport: TestAX.Transport {
  let app = TestAX.Handle(), window = TestAX.Handle(), editor = TestAX.Handle(), row = TestAX.Handle()
  let show = TestAX.Handle(), hide = TestAX.Handle(), other = TestAX.Handle()
  let gutter = CGPoint(x: 33, y: 65), caret = CGRect(x: 80, y: 50, width: 0, height: 20)
  let first = CGPoint(x: 120, y: 90), second = CGPoint(x: 120, y: 115)
  var menu: TestAX.Handle?
  var items = [TestAX.Handle]()
  var fault = ""
  var lostFocus = false

  func application(_: Int32) -> TestAX.Handle { app }
  func processIdentifier(of node: TestAX.Handle) throws -> Int32 { fault == "foreign" && node == menu ? 43 : 42 }
  func focusedElement() throws -> TestAX.Handle { lostFocus ? other : editor }
  func element(at point: CGPoint) throws -> TestAX.Handle {
    if point == gutter { return row }
    if point == CGPoint(x: caret.midX, y: caret.midY) { return fault == "otherLine" ? other : row }
    if point == first { return fault == "occluded" ? other : show }
    if point == second { return hide }
    return other
  }

  func setTimeout(_: Float, on _: TestAX.Handle) throws {}
  func bounds(for _: NSRange, from _: TestAX.Handle) throws -> CGRect { caret }
  func read(_ name: String, from node: TestAX.Handle) throws -> TestAX.ReadValue {
    switch name {
    case kAXFocusedWindowAttribute, kAXWindowAttribute: .element(window)
    case kAXFocusedUIElementAttribute: .element(editor)
    case kAXSelectedTextRangeAttribute: .range(.init(location: 12, length: 0))
    case kAXSelectedRowsAttribute: .elements(fault == "changedRow" && menu != nil ? [other] : [row])
    case kAXPositionAttribute: .point(node == editor ? CGPoint(x: 20, y: 20) : node == hide ? second : first)
    case kAXSizeAttribute: .size(.init(width: 300, height: 200))
    default: try readStructure(name, from: node)
    }
  }

  private func readStructure(_ name: String, from node: TestAX.Handle) throws -> TestAX.ReadValue {
    switch name {
    case kAXRoleAttribute: return role(node)
    case kAXParentAttribute: return try parent(node)
    case kAXChildrenAttribute: return children(node)
    case kAXShownMenuUIElementAttribute:
      if let menu { return .element(menu) }
    case kAXValueAttribute:
      #expect(node == show || node == hide || node == other)
      if fault == "unreadable" { throw TestAX.Failure(.cannotComplete, operation: name) }
      return .string(node == hide ? "Hide Change" : "Show Change")
    case kAXEnabledAttribute: return .bool(true)
    default: break
    }
    throw TestAX.Failure(.noValue, operation: name)
  }

  private func role(_ node: TestAX.Handle) -> TestAX.ReadValue {
    if node == window { return .string(kAXWindowRole) }
    if node == editor { return .string(kAXTextAreaRole) }
    if node == row { return .string(kAXRowRole) }
    return .string(node == menu ? kAXMenuRole : kAXStaticTextRole)
  }

  private func parent(_ node: TestAX.Handle) throws -> TestAX.ReadValue {
    if node == row { return .element(fault == "otherEditor" && menu != nil ? other : editor) }
    if node == menu { return .element(row) }
    if let menu { return .element(fault == "detached" ? editor : menu) }
    throw TestAX.Failure(.noValue, operation: kAXParentAttribute)
  }

  private func children(_ node: TestAX.Handle) -> TestAX.ReadValue {
    if node == window { return .elements(fault == "outside" && menu != nil ? [editor, other] : [editor]) }
    if node == editor { return .elements([row]) }
    if node == row { return .elements(menu.map { [$0] } ?? []) }
    return .elements(node == menu ? items : [])
  }

  func openMenu(_ opened: TestAX.Handle) {
    menu = opened
    switch fault {
    case "showOnly", "appeared": items = [show]
    case "hideOnly": items = [hide]
    case "empty": items = []
    case "duplicate": items = [show, other]
    default: items = [hide, show]
    }
  }

  func isSettable(_: String, on _: TestAX.Handle) throws -> Bool { false }
  func perform(_: TestAX.Action, on _: TestAX.Handle) throws { Issue.record("Unexpected AX action") }
  func selectRow(_: TestAX.Handle, in _: TestAX.Handle) throws { Issue.record("Unexpected selection") }
  func write(_: String, value _: Bool, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: String, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGPoint, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGSize, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
}

struct EditorChangeAXTests {
  static let scenarios = [
    "both",
    "showOnly",
    "hideOnly",
    "dismissed",
    "appeared",
    "empty",
    "otherLine",
    "foreign",
    "detached",
    "occluded",
    "outside",
    "duplicate",
    "replacement",
    "revision",
    "focus",
    "cancelled",
    "incomplete",
    "changedRow",
    "otherEditor",
    "unreadable",
  ]

  @Test(arguments: scenarios)
  func `editor text clicks follow two independent window searches`(_ fault: String) throws {
    var rows = [ConfigurationDocument.CommandRow(
      id: "0",
      name: "",
      isEnabled: true,
      kind: nil,
      content: .mouse(.init(kind: .click(.focused(.leading)))),
    )]
    for label in ["Show Change", "Hide Change"] {
      rows.append(.init(
        id: label,
        name: "",
        isEnabled: true,
        kind: nil,
        content: .uiElement(.init(role: .staticText, property: .value, value: label, meta: .init())),
      ))
    }
    try check(.init(id: "fixture", name: "", isEnabled: true, commands: rows, execution: "concurrent"), fault: fault)
  }

  func check(_ workflow: ConfigurationDocument.Workflow, fault: String) throws {
    let queue = DispatchQueue(label: "EditorChangeFixture")
    try queue.sync {
      let fixture = EditorTransport(), request = TestAX.Request()
      fixture.fault = fault
      let session = try TestAX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: request)
      defer { session.invalidate() }
      let window = try #require(try session.focusedWindow())
      let editor = try session.focusedElement()
      func owns(_ node: TestAX.Element) throws -> Bool { try session.processIdentifier(of: node) == 42 }
      let pending = try session.pendingRowMenu(at: fixture.gutter, in: window, owns: owns)
      if fault == "otherLine" { #expect(pending == nil); return }
      let source = try #require(pending)
      let scenario = try Scenario(fixture: fixture, request: request, session: session, window: window, source: source,
                                  line:
                                  Sim.Line(
                                    bundleID: "com.apple.dt.Xcode",
                                    systemFocusedPID: 42,
                                    target: .init(id: 1, pid: 42, launchDate: Date(timeIntervalSince1970: 10)),
                                    document: UUID(),
                                    revision: UUID(),
                                    editor: editor.key,
                                    range: NSRange(location: 10, length: 20),
                                    selection: session.read(
                                      .selectedTextRange,
                                      of: editor,
                                    ),
                                    frame: session.frame(of: editor),
                                    bounds: fixture.caret,
                                    startCaret: fixture.caret,
                                    endCaret: fixture.caret,
                                  ))
      try scenario.check(workflow)
    }
  }

  private struct Receipt {
    let handle: TestAX.Handle
    let click: UUID
    let owner: Sim.Hit
  }

  private final class Scenario {
    let fixture: EditorTransport
    let request: TestAX.Request
    let session: TestAX.Session
    let window: TestAX.Element
    let source: TestAX.Session.RowMenuSource
    var line: Sim.Line
    var fault: String { fixture.fault }
    var receipt: Receipt?
    init(
      fixture: EditorTransport,
      request: TestAX.Request,
      session: TestAX.Session,
      window: TestAX.Element,
      source: TestAX.Session.RowMenuSource,
      line: Sim.Line,
    ) {
      self.fixture = fixture
      self.request = request
      self.session = session
      self.window = window
      self.source = source
      self.line = line
    }

    func owns(_ node: TestAX.Element) throws -> Bool { try session.processIdentifier(of: node) == 42 }
    var clicks = [CGPoint](), queries = [String]()
    func item(_ node: TestAX.Element) throws -> Sim.Item {
      try .init(
        element: node.key,
        role: .staticText,
        value: session.read(.textValue, of: node),
        enabled: session.read(.enabled, of: node),
        pressable: false,
        position: session.read(
          .position,
          of: node,
        ),
      )
    }

    func menu() throws -> Sim.Menu? {
      guard let opened = fixture.menu else {
        guard try session.pendingRowMenu(at: fixture.gutter, in: window, owns: owns) != nil else {
          throw TestAX.Failure(.invalidElement, operation: "editor")
        }

        return nil
      }
      guard let receipt, receipt.handle == opened,
            let shown = try session.shownRowMenu(after: source, owns: owns)
      else {
        throw TestAX.Failure(.invalidElement, operation: "menu")
      }

      let items = try session.children(of: shown).map { node in
        guard try owns(node), try session.parent(of: node) == shown, try session.window(containing: node) == window,
              try session.read(.role, of: node) == .staticText
        else { throw TestAX.Failure(
          .invalidElement,
          operation: "item",
        ) }

        return try item(node)
      }
      return .init(generation: shown.key, click: receipt.click, owner: receipt.owner, items: items)
    }

    func query(_ value: String) throws -> [Sim.Item]? {
      queries.append(value)
      if queries.count == 4 {
        if fault == "cancelled" { request.cancel() }
        if fault == "incomplete" { return nil }
      }
      var matches = [Sim.Item]()
      try session.scanLabels(
        under: window,
        includingRoot: false,
        role: .staticText,
        attribute: .textValue,
        budget: .controlSearch,
      ) { node, label in
        if label == value { try matches.append(item(node)) }
      }
      return matches
    }

    func run(_ workflow: ConfigurationDocument.Workflow) throws -> Bool {
      try Sim.simulate(workflow, editor: (line: { self.line }, hit: { [self] point in
        guard let node = try? session.element(at: point), (try? owns(node)) == true else { return nil }

        return .init(line: line, element: node.key, point: point)
      }), menu: menu, query: query, perform: { effect in
        switch effect {
        case let .click(token, hit):
          clicks.append(hit.point)
          let opened = TestAX.Handle()
          receipt = Receipt(handle: opened, click: token, owner: hit)
          fixture.openMenu(opened)
        case let .clickText(_, target, point):
          clicks.append(point)
          #expect(!target.pressable)
          if fault == "dismissed" { fixture.menu = nil }
          if fault == "appeared" { fixture.items = [fixture.hide] }
          if fault == "replacement" { fixture.menu = TestAX.Handle() }
          if fault == "revision" { line.revision = UUID() }
          if fault == "focus" { fixture.lostFocus = true }
        }
        return true
      })
    }

    func check(_ workflow: ConfigurationDocument.Workflow) throws {
      let result: Bool
      do {
        result = try run(workflow)
      } catch is CancellationError {
        #expect(fault == "cancelled"); result = false
      } catch let error as TestAX.Failure {
        if fault == "unreadable" {
          #expect(error.kind == .cannotComplete)
        } else { #expect(error.kind == .invalidElement && [
          "foreign",
          "detached",
          "replacement",
          "focus",
          "changedRow",
          "otherEditor",
        ].contains(fault)) }
        result = false
      }
      let success = ["both", "showOnly", "hideOnly", "dismissed", "appeared"].contains(fault)
      #expect(result == success)
      let expected = switch fault {
      case "sidebar": [CGPoint]()
      case "both", "appeared": [fixture.gutter, fixture.first, fixture.second]
      case "hideOnly": [fixture.gutter, fixture.second]
      case "showOnly", "dismissed", "revision", "focus", "replacement", "cancelled", "incomplete": [
          fixture.gutter,
          fixture.first,
        ]
      default: [fixture.gutter]
      }
      #expect(clicks == expected)
      if success || ["empty", "cancelled", "incomplete"].contains(fault) {
        #expect(queries == ["Show Change", "Show Change", "Hide Change", "Hide Change"])
      }
    }
  }
}
