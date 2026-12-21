@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

@Test func `offline AX traversal benchmark records paired counts and medians`() throws {
  let queue = DispatchQueue(label: "AXBenchmarkFixture")
  try queue.sync {
    let fixture = Fixture()
    fixture.artificialLatencyNanoseconds = 100_000
    let session = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { session.invalidate() }
    let root = try #require(try session.focusedWindow())
    try TraversalBenchmark(fixture, session: session, root: root).run()
  }
}

private final class TraversalBenchmark {
  let fixture: Fixture
  let session: AXS.Session
  let root: AXS.Element
  let rows = (0 ..< 120).map { _ in AXS.Handle() }
  let visible: [AXS.Handle]
  var children: [AXS.Handle: [AXS.Handle]] = [:]
  var parents: [AXS.Handle: AXS.Handle] = [:]
  var role: [AXS.Handle: String] = [:]
  var labels: [AXS.Handle: String] = [:]
  var batches = 0, values = 0, roles = 0, childLists = 0

  init(_ fixture: Fixture, session: AXS.Session, root: AXS.Element) {
    self.fixture = fixture
    self.session = session
    self.root = root
    visible = Array(rows[40 ..< 50])
    children[fixture.second] = rows
    role[fixture.second] = kAXOutlineRole
    for row in rows {
      let cell = AXS.Handle(), label = AXS.Handle()
      children[row] = [cell]
      children[cell] = [label]
      parents[row] = fixture.second
      parents[cell] = row
      parents[label] = cell
      role[row] = kAXRowRole
      role[cell] = kAXCellRole
      role[label] = kAXStaticTextRole
      labels[label] = row == rows[12] ? "Target" : "item"
    }
    fixture.settableAttributes[kAXSelectedRowsAttribute] = true
    fixture.attributeOverride = { [unowned self] name, handle in
      switch name {
      case kAXChildrenAttribute:
        childLists += 1
        return .elements(children[handle] ?? [])
      case kAXRowsAttribute: return .elements(rows)
      case kAXParentAttribute: return parents[handle].map(AXS.ReadValue.element)
      case kAXEnabledAttribute: return .bool(true)
      case kAXSelectedRowsAttribute: return .elements(fixture.selectedRowWrites)
      case kAXVisibleRowsAttribute: return .elements(visible)
      case kAXRoleAttribute:
        roles += 1
        return .string(role[handle] ?? kAXGroupRole)
      case kAXTitleAttribute, kAXValueAttribute:
        values += 1
        return labels[handle].map(AXS.ReadValue.string)
      default: return nil
      }
    }
    fixture.batch = { [unowned self] name, handle in
      batches += 1
      let value: AXS.ReadValue? = name == kAXRoleAttribute
        ? role[handle].map(AXS.ReadValue.string)
        : labels[handle].map(AXS.ReadValue.string)
      return (value, children[handle] ?? [])
    }
  }

  func run() throws {
    let full = try measure(expected: rows.count)
    let visibleResult = try measure(visibleOnly: true, expected: visible.count)
    let preferred = try measure(preferred: 12, expected: 1)
    #expect(full > visibleResult && visibleResult > preferred)

    let separate = try selection()
    fixture.ancestry = { [unowned self] node in
      try (.init(rawValue: #require(role[node])), #require(parents[node]))
    }
    let batched = try selection()
    #expect(separate - batched == 8)
    let previous = try selection(hint: 11)
    fixture.outlineState = { [unowned self] node in
      try (.init(rawValue: #require(role[node])), .bool(true))
    }
    let hinted = try selection()
    #expect(batched - hinted == 2)
    let fallback = try selection(hint: nil)
    let stale = try selection(hint: 11)
    #expect(previous - stale == 2)
    let unsupported = try selection(hint: 11, writable: false)
    #expect(stale > fallback && fallback > batched && unsupported < visibleResult)
    fixture.batch = nil
    let individual = try selection(hint: 11)
    #expect(individual > stale)
  }

  func measure(visibleOnly: Bool = false, preferred: Int? = nil, expected: Int) throws -> Int {
    var durations: [Duration] = []
    var counts: [Int] = []
    for _ in 0 ..< 5 {
      fixture.calls = 0
      let start = ContinuousClock.now
      for _ in 0 ..< 2 {
        var observed = 0
        let scope = try preferred.map { index in try #require(try session.sidebarRow(at: index, in: root)) } ?? root
        try session.scanLabels(
          under: scope,
          includingRoot: false,
          role: .staticText,
          attribute: .title,
          budget: .controlSearch,
          visibleRowsOnly: visibleOnly,
        ) { _, _ in observed += 1 }
        #expect(observed == expected)
      }
      counts.append(fixture.calls)
      durations.append(start.duration(to: .now))
    }
    print("AX paired \(expected) labels/pass: \(counts.sorted()[2]) calls, \(durations.sorted()[2])")
    return counts.sorted()[2]
  }

  func findTarget(visibleOnly: Bool, hint: Int? = nil) throws -> AXS.Element? {
    if !visibleOnly, hint == nil, try !session.supportsSidebarSelection(in: root) { return nil }
    let scope = try hint.map { try #require(try session.sidebarRow(at: $0, in: root)) } ?? root
    var matches: [AXS.Element] = []
    batches = 0
    roles = 0
    values = 0
    childLists = 0
    let start = fixture.calls
    try session.scanLabels(
      under: scope,
      includingRoot: false,
      role: .staticText,
      attribute: .textValue,
      budget: visibleOnly ? .controlSearch : .sidebarSearch,
      visibleRowsOnly: visibleOnly,
    ) { element, text in
      if text == "Target" { matches.append(element) }
    }
    #expect(matches.count == (visibleOnly || hint == 11 ? 0 : 1))
    if !visibleOnly, hint == nil {
      let supported = fixture.batch != nil
      let nodes = rows.count * 3
      #expect(values == rows.count)
      #expect(roles == (supported ? 0 : nodes))
      #expect(childLists == (supported ? 1 : nodes + 1))
      #expect(batches == (supported ? nodes : 0))
      #expect(fixture.calls - start == roles + values + childLists + (supported ? nodes : 1))
    }
    return matches.first
  }

  func selection(hint: Int? = 12, writable: Bool = true) throws -> Int {
    fixture.settableAttributes[kAXSelectedRowsAttribute] = writable
    var durations: [Duration] = []
    var counts: [Int] = []
    for _ in 0 ..< 5 {
      fixture.selectedRowWrites.removeAll()
      fixture.calls = 0
      let start = ContinuousClock.now
      #expect(try findTarget(visibleOnly: true) == nil)
      if hint == 11 { #expect(try findTarget(visibleOnly: false, hint: hint) == nil) }
      let index = hint == 12 ? hint : nil
      let target = try findTarget(visibleOnly: false, hint: index)
      if let target {
        let selected = try session.selectSidebarRow(
          containing: target,
          in: root,
          requireOffscreen: true,
          expectedRowIndex: index,
          verify: {
            let verified = try findTarget(visibleOnly: false, hint: index)
            try #require(verified == target)
          },
          canSubmit: { true },
        )
        #expect(selected == .submitted)
      }
      durations.append(start.duration(to: .now))
      counts.append(fixture.calls)
      #expect((target != nil) == writable)
      #expect(fixture.selectedRowWrites == (writable ? [rows[12]] : []))
    }
    print(
      """
      AX selection ancestry=\(fixture.ancestry != nil) outlineBatch=\(fixture.outlineState != nil) \
      scanBatch=\(fixture.batch != nil) hint=\(String(describing: hint)) writable=\(writable): \(counts.sorted()[2]) \
      calls, \(durations.sorted()[2])
      """,
    )
    guard writable else { return counts.sorted()[2] }

    try checkChangedParent()
    return counts.sorted()[2]
  }

  func checkChangedParent() throws {
    fixture.selectedRowWrites.removeAll()
    let target = try #require(try findTarget(visibleOnly: false, hint: 12))
    let row = rows[12]
    defer { parents[row] = fixture.second }
    #expect(throws: AXS.Failure.self) {
      try session.selectSidebarRow(
        containing: target,
        in: root,
        requireOffscreen: true,
        expectedRowIndex: 12,
        verify: {
          parents[row] = AXS.Handle()
        },
        canSubmit: { true },
      )
    }
    #expect(fixture.selectedRowWrites.isEmpty)
  }
}

@Test func `offline repeated lookup survives outline replacement and batch rejection`() throws {
  let queue = DispatchQueue(label: "AXReplacementBenchmarkFixture")
  try queue.sync {
    var callMedians: [Int] = []
    for batching in [true, false] {
      let fixture = Fixture()
      fixture.artificialLatencyNanoseconds = 100_000
      let session = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
      defer { session.invalidate() }

      let outlines = replacementOutlines(fixture, batching: batching)
      var samples: [(calls: Int, elapsed: Duration)] = []
      var successes = 0, failures = 0
      for _ in 0 ..< 5 {
        fixture.focusedWindow = outlines[0]
        fixture.calls = 0
        let start = ContinuousClock.now
        let result = try repeatedLookup(session, fixture: fixture, outlines: outlines)
        successes += result.successes
        failures += result.failures
        samples.append((fixture.calls, start.duration(to: .now)))
      }
      let median = samples.sorted { $0.calls < $1.calls }[2]
      let medianElapsed = samples.map(\.elapsed).sorted()[2]
      callMedians.append(median.calls)
      #expect(successes == 15 && failures == 0)
      #expect(fixture.selectedRowWrites.isEmpty)
      print(
        """
        AX repeated lookup batch=\(batching): \(median.calls) calls, \(medianElapsed), successes=\(successes), \
        failures=\(failures), writes=\(fixture.selectedRowWrites.count)
        """,
      )
    }
    #expect(callMedians.count == 2 && callMedians[0] < callMedians[1])
  }
}

private func replacementOutlines(_ fixture: Fixture, batching: Bool) -> [AXS.Handle] {
  let outlines = [AXS.Handle(), AXS.Handle()]
  var children: [AXS.Handle: [AXS.Handle]] = [:]
  var roles: [AXS.Handle: String] = [:]
  var values: [AXS.Handle: String] = [:]
  for outline in outlines {
    let rows = (0 ..< 120).map { _ in AXS.Handle() }
    children[outline] = rows
    roles[outline] = kAXOutlineRole
    for (index, row) in rows.enumerated() {
      let cell = AXS.Handle(), label = AXS.Handle()
      children[row] = [cell]
      children[cell] = [label]
      children[label] = []
      roles[row] = kAXRowRole
      roles[cell] = kAXCellRole
      roles[label] = kAXStaticTextRole
      values[label] = index == 12 ? "Target" : "item"
    }
  }
  fixture.focusedWindow = outlines[0]
  fixture.attributeOverride = { name, handle in
    switch name {
    case kAXChildrenAttribute: .elements(children[handle] ?? [])
    case kAXRoleAttribute: .string(roles[handle] ?? kAXGroupRole)
    case kAXValueAttribute: values[handle].map(AXS.ReadValue.string)
    default: nil
    }
  }
  if batching {
    fixture.batch = { name, handle in
      let value: AXS.ReadValue? = name == kAXRoleAttribute ? roles[handle].map(AXS.ReadValue.string) : nil
      return (value, children[handle] ?? [])
    }
  }
  return outlines
}

private func repeatedLookup(
  _ session: AXS.Session, fixture: Fixture, outlines: [AXS.Handle],
) throws -> (successes: Int, failures: Int) {
  var successes = 0, failures = 0
  var initialTarget: AXS.Element?
  for run in 0 ..< 3 {
    if run == 2 { fixture.focusedWindow = outlines[1] }
    guard let outline = try session.focusedWindow() else {
      failures += 1
      continue
    }

    var matches: [AXS.Element] = []
    do {
      try session.scanLabels(
        under: outline,
        includingRoot: false,
        role: .staticText,
        attribute: .textValue,
        budget: .controlSearch,
      ) { element, label in
        if label == "Target" { matches.append(element) }
      }
      let expectedMatch = run == 0 || run == 1 && matches.first == initialTarget
        || run == 2 && matches.first != initialTarget
      if matches.count == 1, expectedMatch {
        successes += 1
        if run == 0 { initialTarget = matches[0] }
      } else {
        failures += 1
      }
    } catch {
      failures += 1
    }
  }
  return (successes, failures)
}

@Test func `existing traversal budget is checked after blocking AX returns before effect`() throws {
  let queue = DispatchQueue(label: "AXPostIPCDeadlineFixture")
  try queue.sync {
    let fixture = Fixture()
    let budget = AXS.TraversalBudget.controlSearch
    let components = budget.elapsedLimit.components
    fixture.artificialLatencyNanoseconds = Int(
      components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000 + 100_000_000,
    )
    let session = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: .init())
    defer { session.invalidate() }
    let outline = try #require(try session.focusedWindow())
    fixture.batch = { _, _ in (.string(kAXOutlineRole), []) }
    var visits = 0
    var effects = 0
    #expect(throws: AXS.Failure.self) {
      try session.scanLabels(
        under: outline,
        includingRoot: false,
        role: .staticText,
        attribute: .textValue,
        budget: budget,
      ) { _, _ in
        visits += 1
      }
      effects += 1
    }
    #expect(visits == 0 && effects == 0 && fixture.selectedRowWrites.isEmpty)
  }
}
