@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

let searchHandoffFaults = [
  "stable",
  "unknown",
  "wrongCommand",
  "oldRequest",
  "wrongPID",
  "relaunch",
  "wrongGeneration",
  "unownedWindow",
  "unownedField",
  "oldField",
  "extraWindow",
  "duplicateWindow",
  "foreignWindow",
  "foreignParent",
  "foreignField",
  "detached",
  "cycle",
  "sheet",
  "secure",
  "occupied",
  "readonly",
  "systemFocus",
  "revoked",
  "lateCommand",
  "lateField",
  "lateLaunch",
  "lateWindow",
  "lateFocus",
  "lateParent",
  "cancelled",
  "denied",
  "lateRequest",
  "existing",
  "oversized",
  "sourceChanged",
  "rangeMoved",
  "sourceRevoked",
  "sourceRelaunch",
  "lateSourceRevoked",
  "lateSourceRelaunch",
  "lateMissing",
]

let spotlightCopyFaults = [
  "stale",
  "skipped",
  "otherBoard",
  "missingReceipt",
  "otherRequest",
  "otherWriter",
  "staleWriter",
  "otherVersion",
  "unrelated",
  "normalized",
  "multiple",
  "unreadable",
  "duringRead",
  "revokedDuringRead",
  "lostReceipt",
  "lateReplacement",
  "lateBytes",
  "lateWriter",
  "lateDenied",
  "overflow",
  "baselineChanged",
  "changedBeforeCopy",
  "writerRelaunched",
  "deniedBeforeRead",
]

@Test(arguments: spotlightCopyFaults)
func `spotlight clipboard`(_ fault: String) throws {
  try `check search handoff`(.spotlight, fault)
}

@Test(arguments: [AXS.Session.SearchTransition.Command.openQuickly, .spotlight], searchHandoffFaults)
func `check search handoff`(_ command: AccessibilitySystem.Session.SearchTransition.Command, _ fault: String) throws {
  let test = SearchHandoff(command, fault: fault)
  let queue = DispatchQueue(label: "SelectionTransition")
  try queue.sync { try test.run(on: queue) }
}

private final class SearchHandoff {
  typealias Transition = AXS.Session.SearchTransition
  let request = AXS.Request()
  let origin = Fixture(), fixture = Fixture()
  let generation: Transition.Process = (43, Date(timeIntervalSince1970: 50))
  var sourceProcess: Transition.Process
  var sourceAllowed = true
  func sourceCurrent() -> Bool { sourceAllowed && sourceProcess == generation }
  typealias Copy = AXS.Session.SpotlightCopy
  let board = UUID()
  var version: Copy.Version
  var copyReceipt: Copy.Receipt?
  var items: [Data]? = [Data("e\u{301}😀".utf8)]
  var clipboardReads = 0, clipboardAllowed = true
  var copy: Copy?
  let command: Transition.Command
  let fault: String
  let panel = AXS.Handle(), other = AXS.Handle()
  var field: AXS.Handle { fixture.first }
  var container = AXS.Handle()
  var windows: [AXS.Handle] = []
  var process: Transition.Process? = (42, Date(timeIntervalSince1970: 100))
  var permitted = true
  var receipt: Transition.Destination?
  var reads = 0

  init(_ command: Transition.Command, fault: String) {
    self.command = command
    self.fault = fault
    sourceProcess = generation
    version = Copy.Version(board: board, changeCount: fault == "overflow" ? Int.max : 7)
  }

  func run(on queue: DispatchQueue) throws {
    origin.sharedWindow = true
    origin.owners = [origin.second: 43, origin.nested: 43]
    origin.textField = origin.nested
    origin.sourceSelection = "e\u{301}😀"
    let source = try AXS.Session(pid: 43, transport: origin, timeout: 1, queue: queue, request: request)
    let session = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: request)
    defer {
      source.invalidate()
      session.invalidate()
      #expect(origin.searchWrites.isEmpty && origin.pressedHandles.isEmpty && origin.selectedRowWrites.isEmpty)
      #expect(fixture.searchWrites.isEmpty && fixture.pressedHandles.isEmpty && fixture.selectedRowWrites.isEmpty)
    }
    let sourceWindow = try #require(try source.focusedWindow())
    let selection = try #require(try source.textFocus(
      in: sourceWindow,
      capturingSelection: true,
      isCurrent: sourceCurrent,
    ))
    guard try prepareCopy(from: selection, source: source) else { return }

    windows = command == .spotlight ? [] : [fixture.second]
    fixture.textField = fault == "oldField" ? field : command == .spotlight ? nil : fixture.nested
    permitted = fault != "denied"
    if fault == "existing" { windows.append(panel) }
    let prior = try #require(try session.focusedWindow())
    fixture.attributeOverride = { [unowned self] name, node in
      attribute(name, node: node, prior: prior)
    }
    let pending = try #require(try session.pendingSearchTransition(command) { process })
    guard try verifySource(source, selection: selection) else { return }

    // Focus now leaves the source. Only its generation and permission remain observable.
    origin.systemFocus = origin.first
    try presentDestination(session, pending: pending, prior: prior)
    try checkDestination(session, pending: pending)
  }

  func verifySource(_ source: AXS.Session, selection: AXS.Session.TextFocus) throws -> Bool {
    if fault == "sourceChanged" { origin.sourceSelection = "a\u{301}😀" }
    if fault == "rangeMoved" { origin.selectedRange.location += 1 }
    if fault == "sourceRevoked" { sourceAllowed = false }
    if fault == "sourceRelaunch" { sourceProcess.launchDate = .distantFuture }
    let valid = try source.matchesSelectionSearch(after: selection, menuSucceeded: false, isCurrent: sourceCurrent)
    let sourceFault = fault.hasPrefix("source") || fault == "rangeMoved"
    #expect(valid == !sourceFault)
    return valid
  }

  func prepareCopy(from selection: AXS.Session.TextFocus, source: AXS.Session) throws -> Bool {
    if command == .spotlight {
      var samples = 0
      if fault == "changedBeforeCopy" { origin.sourceSelection = "a\u{301}😀" }
      copy = try source.pendingSpotlightCopy(
        from: selection,
        currentProcess: { sourceProcess },
        isCurrent: sourceCurrent,
        version: {
          samples += 1
          if fault == "baselineChanged", samples == 2 { version.changeCount += 1 }
          return version
        },
      )
      #expect((copy == nil) == ["overflow", "baselineChanged", "changedBeforeCopy"].contains(fault))
      guard let copy else { return false }

      simulateCopy(copy)
    }
    let copied = clipboardMatches()
    #expect(copied == (!spotlightCopyFaults.contains(fault) || fault.hasPrefix("late")))
    if [
      "stale",
      "skipped",
      "otherBoard",
      "missingReceipt",
      "otherRequest",
      "otherWriter",
      "staleWriter",
      "otherVersion",
      "deniedBeforeRead",
    ].contains(fault) {
      #expect(clipboardReads == 0)
    }
    return copied
  }

  func simulateCopy(_ copy: Copy) {
    // The simulated Copy handler and the pasteboard report independently.
    copyReceipt = .init(
      request: copy.id,
      writer: generation,
      version: .init(board: board, changeCount: 8),
    )
    version.changeCount = 8
    switch fault {
    case "stale": version.changeCount = 7
    case "skipped": version.changeCount = 9
    case "otherBoard": version.board = UUID()
    case "missingReceipt": copyReceipt = nil
    case "otherRequest": copyReceipt?.request = UUID()
    case "otherWriter": copyReceipt?.writer.pid = 42
    case "staleWriter": copyReceipt?.writer.launchDate = .distantFuture
    case "otherVersion": copyReceipt?.version.changeCount = 7
    default: changeItems()
    }
  }

  func changeItems() {
    switch fault {
    case "deniedBeforeRead": clipboardAllowed = false
    case "unrelated": items = [Data("a\u{301}😀".utf8)]
    case "normalized": items = [Data("é😀".utf8)]
    case "multiple": items?.append(Data())
    case "unreadable": items = nil
    default: break
    }
  }

  func clipboardMatches() -> Bool {
    guard let copy else { return command == .openQuickly }

    return copy.matches(
      currentProcess: { sourceProcess },
      isCurrent: { sourceAllowed && clipboardAllowed },
      version: { version },
      receipt: { copyReceipt },
      utf8Items: {
        clipboardReads += 1
        if fault == "duringRead" { version.changeCount += 1 }
        if fault == "writerRelaunched" { sourceProcess.launchDate = .distantFuture }
        if fault == "revokedDuringRead" { clipboardAllowed = false }
        if fault == "lostReceipt" { copyReceipt = nil }
        return items
      },
    )
  }
}

private extension SearchHandoff {
  func attribute(_ name: String, node: AXS.Handle, prior: AXS.Element) -> AXS.ReadValue? {
    switch name {
    case kAXWindowsAttribute: return .elements(windows)
    case kAXRoleAttribute:
      return role(node)
    case kAXWindowAttribute where node == container: return .element(panel)
    case kAXParentAttribute:
      if node == field { return .element(container) }
      if node == container { return .element(fault == "cycle" ? field : panel) }
    case kAXChildrenAttribute:
      return children(node)
    case kAXValueAttribute:
      reads += 1
      if reads == 2 { changeEvidence(prior) }
    default: break
    }
    return nil
  }

  func role(_ node: AXS.Handle) -> AXS.ReadValue? {
    if node == panel { return .string(kAXWindowRole) }
    if node == container { return .string(kAXGroupRole) }
    if node == other { return .string(kAXSheetRole) }
    return nil
  }

  func children(_ node: AXS.Handle) -> AXS.ReadValue? {
    if node == panel, fault == "oversized" { return .elements(Array(
      repeating: container,
      count: AXS.TraversalBudget.controlSearch.maximumNodes,
    )) }
    if node == panel { return .elements(fault == "sheet" ? [container, other] : [container]) }
    if node == container { return .elements(fault == "detached" ? [] : [field]) }
    return nil
  }

  func changeEvidence(_ prior: AXS.Element) {
    switch fault {
    case "revoked": permitted = false
    case "lateSourceRevoked": sourceAllowed = false
    case "lateSourceRelaunch": sourceProcess.launchDate = .distantFuture
    case "lateCommand": receipt?.command = command == .spotlight ? .openQuickly : .spotlight
    case "lateMissing": receipt = nil
    case "lateReplacement": version.changeCount += 1
    case "lateBytes": items = [Data("other".utf8)]
    case "lateWriter": copyReceipt?.writer.pid = 42
    case "lateDenied": clipboardAllowed = false
    default: changeDestination(prior)
    }
  }

  func changeDestination(_ prior: AXS.Element) {
    switch fault {
    case "lateRequest": receipt?.request = UUID()
    case "lateField": receipt?.field = prior
    case "lateLaunch": process = (42, .distantFuture)
    case "lateWindow": windows.append(other)
    case "lateFocus": fixture.systemFocus = other
    case "lateParent": container = AXS.Handle()
    case "cancelled": request.cancel()
    default: break
    }
  }

  func presentDestination(_ session: AXS.Session, pending: Transition, prior: AXS.Element) throws {
    // Provider identities are supplied independently of AX focus and window order.
    fixture.hitOverride = { [panel, field] in $0 == .zero ? panel : field }
    let expectedWindow = try session.element(at: .zero)
    let expectedField = try session.element(at: CGPoint(x: 1, y: 1))
    let original = try #require(process)
    if fault != "unknown" {
      receipt = .init(
        request: pending.id,
        command: command,
        process: original,
        window: expectedWindow,
        field: expectedField,
      )
      if fault == "oldRequest" { receipt?.request = UUID() }
      if fault == "wrongCommand" { receipt?.command = command == .spotlight ? .openQuickly : .spotlight }
      if fault == "wrongGeneration" { receipt?.process.launchDate = .distantFuture }
      if fault == "unownedWindow" { receipt?.window = prior }
      if fault == "unownedField" { receipt?.field = prior }
    }
    if fault != "existing" { windows.insert(panel, at: 0) }
    fixture.focusedWindow = panel
    fixture.textField = field
    fixture.fieldWindow = panel
    fixture.systemFocus = fault == "systemFocus" ? other : field
    fixture.searchValue = fault == "occupied" ? "busy" : ""
    fixture.secureField = fault == "secure"
    fixture.settableAttributes[kAXSelectedTextAttribute] = fault != "readonly"
    changeOwnership(original)
  }

  func changeOwnership(_ original: Transition.Process) {
    if fault == "wrongPID" { process = (43, original.launchDate) }
    if fault == "relaunch" { process = (42, .distantFuture) }
    if fault == "extraWindow" { windows.append(other) }
    if fault == "duplicateWindow" { windows.append(panel) }
    if fault == "foreignWindow" { fixture.owners[panel] = 43 }
    if fault == "foreignParent" { fixture.owners[container] = 43 }
    if fault == "foreignField" { fixture.owners[field] = 43 }
  }

  func checkDestination(_ session: AXS.Session, pending: Transition) throws {
    func verify() throws -> Bool {
      try session.matchesSearchDestination(
        after: pending,
        currentProcess: { process },
        isCurrent: { permitted && sourceCurrent() },
        destination: { receipt },
      )
        && clipboardMatches()
    }
    if fault == "cancelled" {
      #expect(throws: CancellationError.self) { try verify() }
    } else if fault == "oversized" {
      do {
        _ = try verify(); Issue.record("Expected traversal limit")
      } catch let failure as AXS.Failure { #expect(failure.kind == .traversalLimitReached) }
    } else {
      let matched = try verify()
      #expect(matched == (fault == "stable"))
    }
    if fault == "stable" || fault.hasPrefix("late") || fault == "revoked" {
      #expect(reads == 2)
    } else if fault != "occupied", fault != "cancelled" { #expect(reads == 0) }
    if command == .openQuickly { #expect(clipboardReads == 0) }
    if fault == "stable", command == .spotlight { #expect(clipboardReads == 2) }
    if ["lateReplacement", "lateWriter", "lateDenied"].contains(fault) { #expect(clipboardReads == 1) }
  }
}
