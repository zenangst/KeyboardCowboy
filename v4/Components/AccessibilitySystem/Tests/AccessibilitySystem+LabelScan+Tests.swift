@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test(arguments: ["visible", "all", "changed", "foreign", "unsupported"])
func `visible row scans require a stable subset and preserve nested duplicates`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, root in
    let outline = fixture.second, first = AXS.Handle(), last = AXS.Handle()
    let hidden = AXS.Handle(), nested = AXS.Handle()
    let rows = [first, hidden, last]
    var reads = 0
    fixture.attributeOverride = { name, node in
      if node == outline, name == kAXChildrenAttribute { return .elements(rows) }
      if node == outline, name == kAXVisibleRowsAttribute {
        reads += 1
        if scenario == "unsupported" { throw AXS.Failure(.attributeUnsupported, operation: name) }
        if scenario == "foreign" { return .elements([nested]) }
        return .elements(scenario == "changed" && reads > 1 ? [first] : [first, last])
      }
      if name == kAXValueAttribute { return .string("Target") }
      throw AXS.Failure(.invalidConfiguration, operation: name)
    }
    fixture.batch = { _, node in
      if node == last { return (.string(kAXRowRole), [nested]) }
      if node == hidden { #expect(scenario == "all") }
      return (.string(kAXStaticTextRole), [])
    }
    var matches = 0
    func scan() throws {
      try session.scanLabels(
        under: root,
        includingRoot: false,
        role: .staticText,
        attribute: .textValue,
        budget: .controlSearch,
        visibleRowsOnly: scenario != "all",
      ) { _, _ in matches += 1 }
    }
    if scenario == "visible" || scenario == "all" {
      try scan()
      #expect(matches == (scenario == "visible" ? 2 : 3))
      #expect(reads == (scenario == "visible" ? 2 : 0))
    } else {
      #expect(throws: AXS.Failure.self) { try scan() }
    }
  }
}

@Test func `large control scans batch each node and never skip a late duplicate`() throws {
  try withGeometryFixture { fixture, session, window in
    let nodes = (0 ..< 1500).map { _ in AXS.Handle() }
    var requests = 0
    fixture.batch = { name, handle in
      requests += 1
      guard name == kAXDescriptionAttribute else { throw AXS.Failure(.invalidConfiguration, operation: name) }

      if handle == fixture.second { return (nil, nodes) }
      return (handle == nodes.first || handle == nodes.last ? .string("Match") : nil, [])
    }
    defer { fixture.batch = nil }
    fixture.attributeOverride = { name, _ in throw AXS.Failure(.invalidConfiguration, operation: name) }
    var matches = 0
    func scan(_ budget: AXS.TraversalBudget) throws {
      try session.scanLabels(
        under: window,
        includingRoot: true,
        role: nil,
        attribute: .accessibilityDescription,
        budget: budget,
      ) { _, _ in
        matches += 1
      }
    }
    #expect(throws: AXS.Failure.self) { try scan(.init()) }
    #expect(matches == 1)
    #expect(AXS.TraversalBudget.controlSearch.elapsedLimit == .seconds(2))
    #expect(AXS.TraversalBudget.sidebarSearch.elapsedLimit == .seconds(4))
    for budget in [AXS.TraversalBudget.controlSearch, .sidebarSearch] {
      requests = 0
      matches = 0
      try scan(budget)
      #expect(matches == 2)
      #expect(requests == nodes.count + 1)
    }
  }
}

@Test(arguments: [false, true])
func `role-filtered scans read values only on matching roles and descend through other roles`(_ batched: Bool) throws {
  try withGeometryFixture { fixture, session, window in
    let root = fixture.second, child = fixture.first
    if batched {
      fixture.batch = { name, handle in
        guard name == kAXRoleAttribute else { throw AXS.Failure(.invalidConfiguration, operation: name) }

        return handle == root ? (.string(kAXWindowRole), [child]) : (.string(kAXStaticTextRole), [])
      }
    }
    fixture.attributeOverride = { name, handle in
      if name == kAXValueAttribute, handle == child { return .string("Target") }
      if !batched, name == kAXRoleAttribute { return .string(handle == root ? kAXWindowRole : kAXStaticTextRole) }
      if !batched, name == kAXChildrenAttribute { return .elements(handle == root ? [child] : []) }
      throw AXS.Failure(.invalidConfiguration, operation: name)
    }
    var labels = [String]()
    try session.scanLabels(
      under: window,
      includingRoot: true,
      role: .staticText,
      attribute: .textValue,
      budget: .controlSearch,
    ) { _, text in
      labels.append(text)
    }
    #expect(labels == ["Target"])
  }
}

@Test(arguments: ["recovered", "unreadableRole", "unreadableChildren", "newDuplicate"])
func `second scan recovers a boxed AXRole error only with complete subtree evidence`(_ scenario: String) throws {
  try withGeometryFixture { fixture, session, window in
    let nodes = (0 ..< 104).map { _ in AXS.Handle() }
    let child = AXS.Handle(), root = fixture.second
    var error = AXError.illegalArgument
    let boxed = try #require(AXValueCreate(.axError, &error))
    var pass = 0, visits = 0, childVisits = 0
    var fallback: [String] = []
    fixture.batch = { name, node in
      visits += 1
      if node == nodes[103] {
        #expect(visits == 104 && name == kAXRoleAttribute)
        if pass == 2 { return try AXS.NativeTransport().decodePair(boxed, kCFNull, name: name) }
        return (.string(kAXGroupRole), [child])
      }
      if node == child { childVisits += 1 }
      return (.string(node == nodes[0] || node == child ? kAXButtonRole : kAXGroupRole), [])
    }
    fixture.attributeOverride = { name, node in
      if node == root, name == kAXChildrenAttribute { return .elements(nodes) }
      if node == nodes[103] {
        fallback.append(name)
        if name == kAXRoleAttribute, scenario != "unreadableRole" { return .string(kAXGroupRole) }
        if name == kAXChildrenAttribute, scenario != "unreadableChildren" { return .elements([child]) }
        throw AXS.Failure(.other, operation: name, rawAXStatus: AXError.illegalArgument.rawValue)
      }
      if name == kAXDescriptionAttribute {
        return .string(node == nodes[0] || (pass == 2 && scenario == "newDuplicate") ? "Issues" : "Other")
      }
      throw AXS.Failure(.cannotComplete, operation: name)
    }
    func scan() throws -> [AXS.Element] {
      pass += 1
      visits = 0
      return try issueMatches(session, in: window)
    }
    let first = try scan()
    try #require(first.count == 1 && childVisits == 1)
    do {
      let second = try scan()
      #expect(childVisits == 2)
      #expect(second.count == (scenario == "newDuplicate" ? 2 : 1))
      if first == second { try session.perform(.press, on: first[0]) }
    } catch let failure as AXS.Failure {
      #expect(scenario == "unreadableRole" || scenario == "unreadableChildren")
      #expect(failure.rawAXStatus == -25201 && failure.operation == fallback.last)
    }
    #expect(fallback == (scenario == "unreadableRole" ? [kAXRoleAttribute] : [kAXRoleAttribute, kAXChildrenAttribute]))
    #expect(fixture.pressedHandles == (scenario == "recovered" ? [nodes[0]] : []))
  }
}

@Test(arguments: [false, true], ["scanAttributes", kAXDescriptionAttribute, kAXChildrenAttribute, kAXRoleAttribute])
func `rejected attribute batch requires separate label and children reads`(unreadable: Bool, operation: String) throws {
  try withGeometryFixture { fixture, session, window in
    let root = fixture.second, child = fixture.first
    let filterRole = operation == kAXRoleAttribute
    fixture.batch = { _, handle in
      if handle ==
        root { throw AXS.Failure(.other, operation: operation, rawAXStatus: AXError.illegalArgument.rawValue) }
      return (.string(filterRole ? kAXStaticTextRole : "Target"), [])
    }
    fixture.attributeOverride = { name, handle in
      if filterRole, name == kAXRoleAttribute, handle == root { return .string(kAXStaticTextRole) }
      if name == kAXDescriptionAttribute, handle == root || filterRole { return .string("Target") }
      if handle == root, name == kAXChildrenAttribute, !unreadable { return .elements([child]) }
      throw AXS.Failure(.cannotComplete, operation: name)
    }
    var matches = 0
    do {
      try session.scanLabels(
        under: window,
        includingRoot: true,
        role: filterRole ? .staticText : nil,
        attribute: .accessibilityDescription,
        budget: .controlSearch,
      ) { _, label in
        if label == "Target" { matches += 1 }
      }
      #expect(!unreadable && matches == 2)
    } catch let failure as AXS.Failure {
      #expect(unreadable && failure.kind == .cannotComplete && failure.operation == kAXChildrenAttribute)
    }
  }
}

@Test func `batched AX errors cannot hide unreadable children or labels`() throws {
  let transport = AXS.NativeTransport()
  var missing = AXError.attributeUnsupported, failed = AXError.cannotComplete
  let absent = try #require(AXValueCreate(.axError, &missing))
  let error = try #require(AXValueCreate(.axError, &failed))
  let pair = try transport.decodePair(kCFNull, absent, name: kAXDescriptionAttribute)
  #expect(pair.0 == nil && pair.1.isEmpty)
  for (label, children) in [(error as CFTypeRef, kCFNull as CFTypeRef), (absent, error)] {
    do {
      _ = try transport.decodePair(label, children, name: kAXDescriptionAttribute)
      Issue.record("Unreadable subtree treated as empty")
    } catch let failure as AXS.Failure {
      #expect(failure.kind == .cannotComplete)
    }
  }
  #expect(throws: AXS.Failure.self) { try transport.decodePair(absent, "bad" as CFString, name: kAXDescriptionAttribute)
  }
}

private func issueMatches(_ session: AXS.Session, in window: AXS.Element) throws -> [AXS.Element] {
  var matches: [AXS.Element] = []
  try session.scanLabels(
    under: window,
    includingRoot: false,
    role: .button,
    attribute: .accessibilityDescription,
    budget: .controlSearch,
  ) { node, text in
    if text == "Issues" { matches.append(node) }
  }
  return matches
}
