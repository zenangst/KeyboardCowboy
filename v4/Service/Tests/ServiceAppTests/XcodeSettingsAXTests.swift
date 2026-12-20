@testable import AccessibilitySystem
import ApplicationServices
import Configuration
import Foundation
@testable import ServiceApp
import Testing

private typealias AX = AccessibilitySystem
private typealias Sim = XcodeChainSimulation

private final class SettingsTransport: AX.Transport {
  let app = AX.Handle(), document = AX.Handle(), settings = AX.Handle()
  let general = AX.Handle(), pane = AX.Handle(), button = AX.Handle(), other = AX.Handle()
  let point = CGPoint(x: -127, y: 89)
  let paneID = UUID(), choiceID = UUID()
  let request = AX.Request()
  var opened = false, selected = false
  var hits = 0
  var fault = "", appearance = ""

  func application(_: Int32) -> AX.Handle { app }
  func processIdentifier(of node: AX.Handle) throws -> Int32 { fault == "foreignPane" && node == pane ? 43 : 42 }
  func focusedElement() throws -> AX.Handle { opened ? settings : document }
  func element(at location: CGPoint) throws -> AX.Handle {
    hits += 1
    if hits == 2 && fault == "cancelled" { request.cancel() }
    if location != point || (hits == 2 && fault == "covered") { return other }
    return general
  }

  func setTimeout(_: Float, on _: AX.Handle) throws {}
  func actionNames(on node: AX.Handle) throws -> [String] { node == button && fault != "noPress" ? [kAXPressAction] :
    [] }
  func read(_ name: String, from node: AX.Handle) throws -> AX.ReadValue {
    switch name {
    case kAXWindowsAttribute: return .elements(opened ? [document, settings] : [document])
    case kAXFocusedWindowAttribute: return .element(try focusedElement())
    case kAXWindowAttribute: return .element(node == general && fault == "wrongWindow" ? document : settings)
    case kAXRoleAttribute:
      if node == document || node == settings { return .string(kAXWindowRole) }
      if node == pane { return .string(kAXGroupRole) }
      return .string(node == button ? kAXButtonRole : kAXStaticTextRole)
    case kAXChildrenAttribute:
      if node == settings {
        if selected { return .elements([pane]) }
        return .elements(fault == "duplicate" ? [general, other] : [general])
      }
      return .elements(node == pane ? [button] : [])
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
    throw AX.Failure(.noValue, operation: name)
  }

  func isSettable(_: String, on _: AX.Handle) throws -> Bool { false }
  func bounds(for _: NSRange, from _: AX.Handle) throws -> CGRect { throw AX.Failure(
    .attributeUnsupported,
    operation: "bounds"
  ) }
  func perform(_: AX.Action, on _: AX.Handle) throws { Issue.record("Unexpected AX action") }
  func selectRow(_: AX.Handle, in _: AX.Handle) throws { Issue.record("Unexpected selection") }
  func write(_: String, value _: Bool, to _: AX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: String, to _: AX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGPoint, to _: AX.Handle) throws { Issue.record("Unexpected write") }
  func write(_: String, value _: CGSize, to _: AX.Handle) throws { Issue.record("Unexpected write") }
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
    "stillOpen"
  ]

  @Test(arguments: ["AppearanceDark", "AppearanceLight"], scenarios)
  func `Settings clicks General and closes only the identified recipient`(
    _ appearance: String,
    _ fault: String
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
      let session = try AX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: fixture.request)
      defer { session.invalidate() }
      let document = try #require(try session.focusedWindow())
      let origin = Sim.Destination(
        bundleID: "com.apple.dt.Xcode",
        window: .init(id: 10, pid: 42, launchDate: Date(timeIntervalSince1970: 10)),
        element: document.key,
        generation: UUID(),
        systemFocusedPID: 42
      )
      let expected = [workflow.commands[1].id: fixture.paneID, workflow.commands[2].id: fixture.choiceID]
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
        func owned(_ child: AX.Element, by parent: AX.Element) throws -> Bool {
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
              position: session.read(.position, of: node)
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
                pressable: session.actionNames(on: button).contains(kAXPressAction)
              ))
            }
          }
        }
        return state
      }
      let done = Sim
        .simulate(workflow, observe: { try? observe() }, hit: { try? session.element(at: $0).key }) { effect in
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
              systemFocusedPID: 42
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
            settings?.choice = button.id
            if fault != "missingClose" { recipient = fault == "otherClose" ? origin : opened }
            if fault == "staleClose" { recipient?.element = UUID() }
            if fault == "relaunch" { recipient?.generation = UUID() }
            if fault == "cancelClose" { fixture.request.cancel() }
          case let .close(target, key):
            #expect(target == recipient && key.label == "w" && key.modifiers == [.command])
            trace.append("close")
            if fault != "stillOpen" { fixture.opened = false }
          }
          return true
        }
      let count = switch fault {
      case "ok", "stillOpen": 4
      case "missingClose", "otherClose", "staleClose", "lateClose", "relaunch", "cancelClose": 3
      case "foreignPane", "wrongPane", "detached", "lookalike", "noPress": 2
      default: 1
      }
      #expect(done == (fault == "ok"))
      #expect(trace == Array(["open", "click General", appearance, "close"].prefix(count)))
    }
  }
}
