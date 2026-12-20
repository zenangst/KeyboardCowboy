@testable import AccessibilitySystem
import ApplicationServices
import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

private typealias AX = AccessibilitySystem
private typealias Sim = EditorChangeSimulation

private final class EditorTransport: AX.Transport {
  let app = AX.Handle(), window = AX.Handle(), editor = AX.Handle(), row = AX.Handle()
  let show = AX.Handle(), hide = AX.Handle(), other = AX.Handle()
  let gutter = CGPoint(x: 33, y: 65), caret = CGRect(x: 80, y: 50, width: 0, height: 20)
  let first = CGPoint(x: 120, y: 90), second = CGPoint(x: 120, y: 115)
  var menu: AX.Handle?
  var items = [AX.Handle]()
  var fault = ""
  var lostFocus = false

  func application(_: Int32) -> AX.Handle { app }
  func processIdentifier(of node: AX.Handle) throws -> Int32 { fault == "foreign" && node == menu ? 43 : 42 }
  func focusedElement() throws -> AX.Handle { lostFocus ? other : editor }
  func element(at point: CGPoint) throws -> AX.Handle {
    if point == gutter { return row }
    if point == CGPoint(x: caret.midX, y: caret.midY) { return fault == "otherLine" ? other : row }
    if point == first { return fault == "occluded" ? other : show }
    if point == second { return hide }
    return other
  }

  func setTimeout(_: Float, on _: AX.Handle) throws {}
  func bounds(for _: NSRange, from _: AX.Handle) throws -> CGRect { caret }
  func read(_ name: String, from node: AX.Handle) throws -> AX.ReadValue {
    switch name {
    case kAXFocusedWindowAttribute, kAXWindowAttribute: return .element(window)
    case kAXFocusedUIElementAttribute: return .element(editor)
    case kAXSelectedTextRangeAttribute: return .range(.init(location: 12, length: 0))
    case kAXSelectedRowsAttribute: return .elements(fault == "changedRow" && menu != nil ? [other] : [row])
    case kAXPositionAttribute: return .point(node == editor ? CGPoint(x: 20, y: 20) : node == hide ? second : first)
    case kAXSizeAttribute: return .size(.init(width: 300, height: 200))
    case kAXRoleAttribute:
      if node == window { return .string(kAXWindowRole) }
      if node == editor { return .string(kAXTextAreaRole) }
      if node == row { return .string(kAXRowRole) }
      return .string(node == menu ? kAXMenuRole : kAXStaticTextRole)
    case kAXParentAttribute:
      if node == row { return .element(fault == "otherEditor" && menu != nil ? other : editor) }
      if node == menu { return .element(row) }
      if let menu { return .element(fault == "detached" ? editor : menu) }
    case kAXChildrenAttribute:
      if node == window { return .elements(fault == "outside" && menu != nil ? [editor, other] : [editor]) }
      if node == editor { return .elements([row]) }
      if node == row { return .elements(menu.map { [$0] } ?? []) }
      return .elements(node == menu ? items : [])
    case kAXShownMenuUIElementAttribute:
      if let menu { return .element(menu) }
    case kAXValueAttribute:
      #expect(node == show || node == hide || node == other)
      if fault == "unreadable" { throw AX.Failure(.cannotComplete, operation: name) }
      return .string(node == hide ? "Hide Change" : "Show Change")
    case kAXEnabledAttribute: return .bool(true)
    default: break
    }
    throw AX.Failure(.noValue, operation: name)
  }

  func isSettable(_: String, on _: AX.Handle) throws -> Bool { false }
  func perform(_: AX.Action, on _: AX.Handle) throws { Issue.record("Unexpected AX action") }
  func selectRow(_: AX.Handle, in _: AX.Handle) throws { Issue.record("Unexpected selection") }
  func write(_: String, value _: Bool, to _: AX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: String, to _: AX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGPoint, to _: AX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGSize, to _: AX.Handle) throws { Issue.record("Unexpected write") }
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
    "unreadable"
  ]

  @Test(arguments: scenarios)
  func `editor text clicks follow two independent window searches`(_ fault: String) throws {
    var rows = [ConfigurationDocument.CommandRow(
      id: "0",
      name: "",
      isEnabled: true,
      kind: nil,
      content: .mouse(.init(kind: .click(.focused(.leading))))
    )]
    for label in ["Show Change", "Hide Change"] {
      rows.append(.init(
        id: label,
        name: "",
        isEnabled: true,
        kind: nil,
        content: .uiElement(.init(role: .staticText, property: .value, value: label, meta: .init()))
      ))
    }
    try check(.init(id: "fixture", name: "", isEnabled: true, commands: rows, execution: "concurrent"), fault: fault)
  }

  func check(_ workflow: ConfigurationDocument.Workflow, fault: String) throws {
    let queue = DispatchQueue(label: "EditorChangeFixture")
    try queue.sync {
      let fixture = EditorTransport(), request = AX.Request()
      fixture.fault = fault
      let session = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: request)
      defer { session.invalidate() }
      let window = try #require(try session.focusedWindow())
      let editor = try session.focusedElement()
      func owns(_ node: AX.Element) throws -> Bool { try session.processIdentifier(of: node) == 42 }
      let pending = try session.pendingRowMenu(at: fixture.gutter, in: window, owns: owns)
      if fault == "otherLine" { #expect(pending == nil); return }
      let source = try #require(pending)
      var line = Sim.Line(
        bundleID: "com.apple.dt.Xcode",
        systemFocusedPID: 42,
        target: .init(id: 1, pid: 42, launchDate: Date(timeIntervalSince1970: 10)),
        document: UUID(),
        revision: UUID(),
        editor: editor.key,
        range: NSRange(location: 10, length: 20),
        selection: try session.read(
          .selectedTextRange,
          of: editor
        ),
        frame: try session.frame(of: editor),
        bounds: fixture.caret,
        startCaret: fixture.caret,
        endCaret: fixture.caret
      )
      var receipt: (AX.Handle, UUID, Sim.Hit)?
      var clicks = [CGPoint](), queries = [String]()
      func item(_ node: AX.Element) throws -> Sim.Item {
        try .init(
          element: node.key,
          role: .staticText,
          value: session.read(.textValue, of: node),
          enabled: session.read(.enabled, of: node),
          pressable: false,
          position: session.read(
            .position,
            of: node
          )
        )
      }
      func menu() throws -> Sim.Menu? {
        guard let opened = fixture.menu else {
          guard try session.pendingRowMenu(at: fixture.gutter, in: window, owns: owns) != nil else {
            throw AX.Failure(.invalidElement, operation: "editor")
          }

          return nil
        }
        guard let receipt, receipt.0 == opened, let shown = try session.shownRowMenu(after: source, owns: owns) else {
          throw AX.Failure(.invalidElement, operation: "menu")
        }

        let items = try session.children(of: shown).map { node in
          guard try owns(node), try session.parent(of: node) == shown, try session.window(containing: node) == window,
                try session.read(.role, of: node) == .staticText else { throw AX.Failure(
            .invalidElement,
            operation: "item"
          ) }

          return try item(node)
        }
        return .init(generation: shown.key, click: receipt.1, owner: receipt.2, items: items)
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
          budget: .controlSearch
        ) { node, label in
          if label == value { try matches.append(item(node)) }
        }
        return matches
      }
      func run() throws -> Bool {
        try Sim.simulate(workflow, line: { line }, hit: { point in
          guard let node = try? session.element(at: point), (try? owns(node)) == true else { return nil }

          return .init(line: line, element: node.key, point: point)
        }, menu: menu, query: query) { effect in
          switch effect {
          case let .click(token, hit):
            clicks.append(hit.point)
            let opened = AX.Handle()
            receipt = (opened, token, hit)
            fixture.menu = opened
            switch fault {
            case "showOnly", "appeared": fixture.items = [fixture.show]
            case "hideOnly": fixture.items = [fixture.hide]
            case "empty": fixture.items = []
            case "duplicate": fixture.items = [fixture.show, fixture.other]
            default: fixture.items = [fixture.hide, fixture.show]
            }
          case let .clickText(_, target, point):
            clicks.append(point)
            #expect(!target.pressable)
            if fault == "dismissed" { fixture.menu = nil }
            if fault == "appeared" { fixture.items = [fixture.hide] }
            if fault == "replacement" { fixture.menu = AX.Handle() }
            if fault == "revision" { line.revision = UUID() }
            if fault == "focus" { fixture.lostFocus = true }
          }
          return true
        }
      }
      let result: Bool
      do { result = try run() }
      catch is CancellationError { #expect(fault == "cancelled"); result = false }
      catch let error as AX.Failure {
        if fault == "unreadable" { #expect(error.kind == .cannotComplete) }
        else { #expect(error.kind == .invalidElement && [
          "foreign",
          "detached",
          "replacement",
          "focus",
          "changedRow",
          "otherEditor"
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
          fixture.first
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
