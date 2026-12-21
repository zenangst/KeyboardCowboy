@testable import AccessibilitySystem
import ApplicationServices
import Configuration
import Foundation
@testable import ServiceApp
import Testing

private typealias TestAX = AccessibilitySystem
private typealias Sim = PlayerInteractionSimulation

/// The event model owns receipts. AX reports only the currently visible hierarchy.
private final class PlayerTransport: TestAX.Transport {
  let app = TestAX.Handle(), window = TestAX.Handle(), player = TestAX.Handle(), item = TestAX.Handle()
  var menu: TestAX.Handle?
  var launch: Date? = Date(timeIntervalSince1970: 42)
  var revision: UUID? = UUID()
  var document = "fixture", description = "", title = ""
  var hit = true, foreign = false
  var onTitle: (() -> Void)?

  func openMenu() -> TestAX.Handle {
    let opened = TestAX.Handle()
    menu = opened
    return opened
  }

  func application(_: Int32) -> TestAX.Handle { app }
  func processIdentifier(of handle: TestAX.Handle) throws -> Int32 { foreign && handle == menu ? 43 : 42 }
  func focusedElement() throws -> TestAX.Handle { player }
  func element(at point: CGPoint) throws -> TestAX.Handle { hit && point == CGPoint(x: 15, y: 25) ? player : window }
  func setTimeout(_: Float, on _: TestAX.Handle) throws {}
  func actionNames(on handle: TestAX.Handle) throws -> [String] { handle == item ? [kAXPressAction] : [] }

  func read(_ name: String, from node: TestAX.Handle) throws -> TestAX.ReadValue {
    switch name {
    case kAXFocusedWindowAttribute, kAXWindowAttribute: .element(window)
    case kAXFocusedUIElementAttribute: .element(player)
    case kAXDocumentAttribute: .string(document)
    case kAXDescriptionAttribute where node == player: .string(description)
    case kAXPositionAttribute: .point(.init(x: 10, y: 20))
    case kAXSizeAttribute: .size(.init(width: 640, height: 360))
    default: try hierarchy(name, node)
    }
  }

  private func hierarchy(_ name: String, _ node: TestAX.Handle) throws -> TestAX.ReadValue {
    switch name {
    case kAXRoleAttribute: return role(node)
    case kAXChildrenAttribute: return children(node)
    case kAXParentAttribute:
      if node == item, let menu { return .element(menu) }
      return .element(node == player ? window : player)
    case kAXShownMenuUIElementAttribute where node == player:
      if let menu { return .element(menu) }
    case kAXTitleAttribute where node == item:
      onTitle?()
      return .string(title)
    case kAXEnabledAttribute: return .bool(node == item)
    default: break
    }
    throw TestAX.Failure(.noValue, operation: name)
  }

  private func role(_ node: TestAX.Handle) -> TestAX.ReadValue {
    if node == window { return .string(kAXWindowRole) }
    if node == player { return .string(kAXGroupRole) }
    return .string(node == item ? kAXMenuItemRole : kAXMenuRole)
  }

  private func children(_ node: TestAX.Handle) -> TestAX.ReadValue {
    if node == window { return .elements([player]) }
    if node == player { return .elements(menu.map { [$0] } ?? []) }
    return .elements(node == menu ? [item] : [])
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

struct PlayerAXSimulationTests {
  static let scenarios = [
    "complete",
    "relaunch",
    "revision",
    "document",
    "miss",
    "externalFirst",
    "externalSecond",
    "reused",
    "foreign",
    "staleReceipt",
    "lateLaunch",
    "lateRevision",
    "replaced",
    "firstRevision",
    "secondLaunch",
    "missingLaunch",
    "missingRevision",
  ]

  @Test(arguments: scenarios)
  func `AX player observations require independent continuity and click receipts`(_ fault: String) throws {
    try check(PlayerInteractionSimulationTests().workflow(), fault: fault)
  }

  private func expectedSteps(_ fault: String) -> Int {
    switch fault {
    case "complete": 6
    case "missingLaunch", "missingRevision": 0
    case "relaunch", "revision", "document": 2
    case "externalFirst", "miss", "firstRevision": 3
    case "lateLaunch", "lateRevision", "replaced": 5
    default: 4
    }
  }

  func check(_ row: ConfigurationDocument.Workflow, fault: String) throws {
    let queue = DispatchQueue(label: "PlayerAXFixture")
    try queue.sync {
      let fixture = PlayerTransport()
      let session = try TestAX.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
      defer { session.invalidate() }
      guard case let .uiElement(source) = row.commands[0].content,
            case let .uiElement(first) = row.commands[4].content,
            case let .uiElement(last) = row.commands[5].content else { Issue.record("Invalid player fixture"); return }

      fixture.description = source.value
      fixture.title = first.value
      if fault == "missingLaunch" { fixture.launch = nil }
      if fault == "missingRevision" { fixture.revision = nil }
      let scenario = try Scenario(fixture: fixture, session: session, fault: fault, last: last.value)
      let result = scenario.run(row)
      let steps = ["focus", "left", "right", "right", first.value, last.value]
      let count = expectedSteps(fault)
      #expect(result == (fault == "complete"))
      #expect(scenario.trace == Array(steps.prefix(count)))
      if result { #expect(scenario.queries == [first.value, first.value, last.value, last.value]) }
      if count <= 4 { #expect(scenario.queries.isEmpty) }
    }
  }
}

private final class Scenario {
  let fixture: PlayerTransport
  let session: TestAX.Session
  let fault, last: String
  let launch: Date?
  let revision: UUID?
  let player, window: TestAX.Element
  var evidence: TestAX.Session.PlayerEvidence
  init(fixture: PlayerTransport, session: TestAX.Session, fault: String, last: String) throws {
    self.fixture = fixture
    self.session = session
    self.fault = fault
    self.last = last
    launch = fixture.launch
    revision = fixture.revision
    evidence = try #require(try session.focusedPlayer(description: fixture.description))
    player = try session.focusedElement()
    window = try #require(try session.focusedWindow())
  }

  var preceding: TestAX.Session.PlayerEvidence?
  var receipts = [TestAX.Handle: UUID]()
  var menu: Sim.Menu?
  var trace = [String](), queries = [String]()
  func observe(_ description: String) throws -> Sim.State? {
    guard let launch, let revision else { return nil }

    let active = fixture.menu
    let fresh = try preceding.map { try session.newPlayerMenu(after: $0) } ?? session
      .focusedPlayer(description: description)
    guard fresh == evidence, try session.focusedElement() == player, try session.focusedWindow() == window,
          fixture.launch == launch, fixture.revision == revision, fixture.menu == active else { return nil }

    let pid = try session.processIdentifier(of: player)
    let owner = Sim.Player(
      window: .init(id: 1, pid: pid, launchDate: launch),
      document: revision,
      element: player.key,
      frame: evidence.frame,
    )
    if let shown = evidence.menu {
      guard let active, let receipt = receipts[active] else { return nil }

      menu = .init(generation: shown.key, click: receipt, owner: owner)
    }
    return .init(focusedPID: pid, players: [owner], menu: menu)
  }

  func query(_ title: String) throws -> [Sim.Item]? {
    queries.append(title)
    guard let menu, let shown = evidence.menu else { return nil }

    var items = [Sim.Item]()
    try session.scanLabels(
      under: window,
      includingRoot: false,
      role: nil,
      attribute: .title,
      budget: .controlSearch,
    ) { node, value in
      guard value.utf8.elementsEqual(title.utf8) else { return }
      guard try session.parent(of: node) == shown, try session.window(containing: node) == window,
            try session.processIdentifier(of: node) == menu.owner.window.pid,
            try session.read(.role, of: node).rawValue == kAXMenuItemRole
      else { throw TestAX.Failure(.invalidElement, operation: "menu item") }

      try items.append(.init(
        element: node.key,
        menu: menu,
        title: value,
        enabled: session.read(.enabled, of: node),
        pressable: session.actionNames(on: node).contains(kAXPressAction),
      ))
    }
    return items
  }

  func run(_ row: ConfigurationDocument.Workflow) -> Bool {
    Sim.simulate(row, observe: { try? observe($0) }, focusedHit: { point in
      guard (try? session.matchesPlayerHit(evidence, at: point)) == true else { return nil }

      return try? observe(fixture.description)?.players.first
    }, query: { try? query($0) }, perform: perform)
  }

  private func perform(_ effect: Sim.Effect) -> Bool {
    switch effect {
    case .focus: trace.append("focus")
    case let .click(token, _, _, right):
      trace.append(right ? "right" : "left")
      return click(token, right: right)
    case let .press(item):
      trace.append(item.title)
      fixture.title = last
      if fault == "replaced" { _ = fixture.openMenu() }
      fixture.onTitle = { [weak fixture, fault] in
        if fault == "lateLaunch" { fixture?.launch = .distantFuture }
        if fault == "lateRevision" { fixture?.revision = UUID() }
      }
    }
    return true
  }

  private func click(_ token: UUID, right: Bool) -> Bool {
    if !right {
      if fault == "relaunch" { fixture.launch = .distantFuture }
      if fault == "revision" { fixture.revision = UUID() }
      if fault == "document" { fixture.document = "different" }
      return true
    }
    return openMenu(token)
  }

  private func openMenu(_ token: UUID) -> Bool {
    let second = preceding != nil
    let external = fault == (second ? "externalSecond" : "externalFirst")
    if external {
      _ = fixture.openMenu()
    } else if !second || fault != "reused" {
      let opened = fixture.openMenu()
      receipts[opened] = second && fault == "staleReceipt" ? menu?.click : token
    }
    if !second, fault == "firstRevision" { fixture.revision = UUID() }
    if second, fault == "secondLaunch" { fixture.launch = .distantFuture }
    fixture.foreign = second && fault == "foreign"
    guard let next = try? session.newPlayerMenu(after: evidence) else { return false }

    preceding = evidence
    evidence = next
    if fault == "miss" { fixture.hit = false }
    return true
  }
}
