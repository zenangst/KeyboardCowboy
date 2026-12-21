@testable import AccessibilitySystem
import ApplicationServices
import Configuration
import Foundation
@testable import ServiceApp
import Testing

private typealias TestAX = AccessibilitySystem
private typealias Sim = XcodeChainSimulation

private final class SettingsTransport: TestAX.Transport {
  let app = TestAX.Handle(), document = TestAX.Handle(), settings = TestAX.Handle()
  let general = TestAX.Handle(), pane = TestAX.Handle(), button = TestAX.Handle(), other = TestAX.Handle()
  let point = CGPoint(x: -127, y: 89)
  let paneID = UUID(), choiceID = UUID()
  let request = TestAX.Request()
  var opened = false, selected = false
  var hits = 0
  var fault = "", appearance = ""

  func application(_: Int32) -> TestAX.Handle { app }
  func processIdentifier(of node: TestAX.Handle) throws -> Int32 { fault == "foreignPane" && node == pane ? 43 : 42 }
  func focusedElement() throws -> TestAX.Handle { opened ? settings : document }
  func element(at location: CGPoint) throws -> TestAX.Handle {
    hits += 1
    if hits == 2, fault == "cancelled" { request.cancel() }
    if location != point || (hits == 2 && fault == "covered") { return other }
    return general
  }

  func setTimeout(_: Float, on _: TestAX.Handle) throws {}
  func actionNames(on node: TestAX.Handle) throws -> [String] { node == button && fault != "noPress" ?
    [kAXPressAction] :
    []
  }

  func read(_ name: String, from node: TestAX.Handle) throws -> TestAX.ReadValue {
    switch name {
    case kAXWindowsAttribute: .elements(opened ? [document, settings] : [document])
    case kAXFocusedWindowAttribute: try .element(focusedElement())
    case kAXWindowAttribute: .element(node == general && fault == "wrongWindow" ? document : settings)
    case kAXRoleAttribute: role(node)
    case kAXChildrenAttribute: children(node)
    default: try attribute(name, node)
    }
  }

  private func role(_ node: TestAX.Handle) -> TestAX.ReadValue {
    if node == document || node == settings { return .string(kAXWindowRole) }
    if node == pane { return .string(kAXGroupRole) }
    return .string(node == button ? kAXButtonRole : kAXStaticTextRole)
  }

  private func children(_ node: TestAX.Handle) -> TestAX.ReadValue {
    if node == settings {
      if selected { return .elements([pane]) }
      return .elements(fault == "duplicate" ? [general, other] : [general])
    }
    return .elements(node == pane ? [button] : [])
  }

  private func attribute(_ name: String, _ node: TestAX.Handle) throws -> TestAX.ReadValue {
    switch name {
    case kAXParentAttribute: return .element(node == button && fault != "detached" ? pane : settings)
    case kAXEnabledAttribute: return .bool(true)
    case kAXValueAttribute: return .string("General")
    case kAXPositionAttribute:
      if fault == "missingPosition" { break }
      return .point(hits > 0 && fault == "moved" ? .zero : point)
    case kAXDescriptionAttribute: return .string(appearance)
    case kAXIdentifierAttribute:
      if node == pane { return .string(fault == "wrongPane" ? choiceID.uuidString : paneID.uuidString) }
      return .string(fault == "lookalike" ? paneID.uuidString : choiceID.uuidString)
    default: break
    }
    throw TestAX.Failure(.noValue, operation: name)
  }

  func isSettable(_: String, on _: TestAX.Handle) throws -> Bool { false }
  func bounds(for _: NSRange, from _: TestAX.Handle) throws -> CGRect { throw TestAX.Failure(
    .attributeUnsupported,
    operation: "bounds",
  ) }
  func perform(_: TestAX.Action, on _: TestAX.Handle) throws { Issue.record("Unexpected AX action") }
  func selectRow(_: TestAX.Handle, in _: TestAX.Handle) throws { Issue.record("Unexpected selection") }
  func write(_: String, value _: Bool, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: String, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGPoint, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGSize, to _: TestAX.Handle) throws { Issue.record("Unexpected write") }
}

struct XcodeSettingsAXTests {
  static let scenarios = [
    "ok",
    "duplicate",
    "wrongWindow",
    "missingPosition",
    "covered",
    "moved",
    "cancelled",
    "foreignPane",
    "wrongPane",
    "detached",
    "lookalike",
    "noPress",
    "missingClose",
    "otherClose",
    "staleClose",
    "lateClose",
    "relaunch",
    "cancelClose",
    "stillOpen",
  ]

  @Test(arguments: ["AppearanceDark", "AppearanceLight"], scenarios)
  func `Settings clicks General and closes only the identified recipient`(
    _ appearance: String,
    _ fault: String,
  ) throws {
    let workflow = XcodeChainSimulationTests().workflow(["Settings…", "General", appearance, "close"])
    try check(workflow, appearance: appearance, fault: fault)
  }

  func check(_ workflow: ConfigurationDocument.Workflow, appearance: String, fault: String) throws {
    let queue = DispatchQueue(label: "SettingsFixture")
    try queue.sync {
      let fixture = SettingsTransport()
      fixture.fault = fault
      fixture.appearance = appearance
      let session = try TestAX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: fixture.request)
      defer { session.invalidate() }
      let document = try #require(try session.focusedWindow())
      let origin = Sim.Destination(
        bundleID: "com.apple.dt.Xcode",
        window: .init(id: 10, pid: 42, launchDate: Date(timeIntervalSince1970: 10)),
        element: document.key,
        generation: UUID(),
        systemFocusedPID: 42,
      )
      let expected = [workflow.commands[1].id: fixture.paneID, workflow.commands[2].id: fixture.choiceID]
      let scenario = SettingsScenario(
        fixture: fixture, session: session, document: document, origin: origin, expected: expected,
      )
      let done = Sim.simulate(
        workflow, observe: { try? scenario.observe() }, hit: { try? session.element(at: $0).key },
        perform: scenario.perform,
      )
      let count = switch fault {
      case "ok", "stillOpen": 4
      case "missingClose", "otherClose", "staleClose", "lateClose", "relaunch", "cancelClose": 3
      case "foreignPane", "wrongPane", "detached", "lookalike", "noPress": 2
      default: 1
      }
      #expect(done == (fault == "ok"))
      #expect(scenario.trace == Array(["open", "click General", appearance, "close"].prefix(count)))
    }
  }
}

private final class SettingsScenario {
  let fixture: SettingsTransport
  let session: TestAX.Session
  let document: TestAX.Element
  let origin: Sim.Destination
  let expected: [String: UUID]
  var fault: String { fixture.fault }
  init(
    fixture: SettingsTransport, session: TestAX.Session, document: TestAX.Element,
    origin: Sim.Destination, expected: [String: UUID],
  ) {
    self.fixture = fixture
    self.session = session
    self.document = document
    self.origin = origin
    self.expected = expected
  }

  var settings: Sim.Settings?, recipient: Sim.Destination?, opened: Sim.Destination?
  var closeReads = 0
  var trace = [String]()
  func observe() throws -> Sim.State? {
    guard let window = try session.focusedWindow(), try session.focusedElement() == window,
          try session.processIdentifier(of: window) == 42,
          try session.attachedSheets(of: window).isEmpty else { return nil }

    let windows = try session.windows()
    guard windows == (window == document ? [document] : [document, window]) else { return nil }

    var state = Sim.State(destination: origin, windows: [10], expectedResults: expected)
    if window == document { return state }
    state.windows.insert(11)
    state.destination.window = origin.window.replacingWindow(with: 11)
    state.destination.element = window.key
    state.settings = settings
    if recipient != nil {
      closeReads += 1
      if fault == "lateClose", closeReads == 3 { recipient = origin }
      state.closeTarget = recipient
    }
    return try controls(in: window, initial: state)
  }

  private func controls(in window: TestAX.Element, initial: Sim.State) throws -> Sim.State? {
    var state = initial
    func owned(_ child: TestAX.Element, by parent: TestAX.Element) throws -> Bool {
      try session.processIdentifier(of: child) == 42 && session.parent(of: child) == parent && session
        .window(containing: child) == window
    }
    for node in try session.children(of: window) {
      guard try owned(node, by: window) else { return nil }

      if try session.read(.role, of: node) == .staticText {
        try state.controls.append(.init(
          id: node.key,
          owner: state.destination,
          container: window.key,
          role: .staticText,
          property: .value,
          value: session.read(.textValue, of: node),
          enabled: session.read(.enabled, of: node),
          pressable: false,
          position: session.read(.position, of: node),
        ))
      } else {
        guard try session.read(.role, of: node) == .group,
              let pane = try UUID(uuidString: session.read(.identifier, of: node)) else { return nil }

        state.settings?.pane = pane
        for button in try session.children(of: node) {
          guard try owned(button, by: node), try session.read(.role, of: button) == .button,
                let id = try UUID(uuidString: session.read(.identifier, of: button)) else { return nil }

          try state.controls.append(.init(
            id: id,
            owner: state.destination,
            container: pane,
            role: .button,
            property: .description,
            value: session.read(.accessibilityDescription, of: button),
            enabled: session.read(.enabled, of: button),
            pressable: session.actionNames(on: button).contains(kAXPressAction),
          ))
        }
      }
    }
    return state
  }

  func perform(_ effect: Sim.Effect) -> Bool {
    switch effect {
    case let .open(token, path):
      #expect(path == ["Xcode", "Settings…"])
      trace.append("open")
      fixture.opened = true
      // Pin the simulated window recipient before any selector or appearance lookup.
      guard let panel = try? session.windows().first(where: { $0 != document }) else { return false }

      opened = .init(
        bundleID: origin.bundleID,
        window: origin.window.replacingWindow(with: 11),
        element: panel.key,
        generation: origin.generation,
        systemFocusedPID: 42,
      )
      settings = .init(openedBy: token, pane: UUID(), choice: UUID())
    case let .clickText(selector, point):
      #expect(point == fixture.point && fixture.hits == 2 && !selector.pressable)
      trace.append("click General")
      settings?.selector = selector.id
      fixture.selected = true
    case let .press(button):
      #expect(button.id == fixture.choiceID && button.container == fixture.paneID)
      trace.append(button.value)
      choose(button)
    case let .close(target, key):
      #expect(target == recipient && key.label == "w" && key.modifiers == [.command])
      trace.append("close")
      if fault != "stillOpen" { fixture.opened = false }
    }
    return true
  }

  private func choose(_ button: Sim.Control) {
    settings?.choice = button.id
    if fault != "missingClose" { recipient = fault == "otherClose" ? origin : opened }
    if fault == "staleClose" { recipient?.element = UUID() }
    if fault == "relaunch" { recipient?.generation = UUID() }
    if fault == "cancelClose" { fixture.request.cancel() }
  }
}
