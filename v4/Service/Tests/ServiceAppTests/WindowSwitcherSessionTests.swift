import AppKit
@testable import ServiceApp
import Testing

private typealias Picker = WindowSwitcherSession<Int>

private func item(_ id: CGWindowID, pid: pid_t = 10, launch: Date? = .distantPast, element: Int = 1) -> Picker.Item {
  .init(target: .init(id: id, pid: pid, launchDate: launch), element: element)
}

@MainActor @Test
private func `switcher refreshes incomplete candidates once and never raises a replacement`() async throws {
  for replacement in [false, true] {
    let selected = item(2)
    var reads = 0
    var attempts = 0
    let session = Picker(enumerate: {
      try WindowFocusTarget.readCandidates { incomplete in
        reads += 1
        if reads == 1 { return [selected] }
        incomplete = reads == 2 || replacement
        return incomplete ? [] : [selected]
      }
    }, ownsFocus: { true })
    try await session.open()
    let result = try await session.confirm(activate: { _ in
      attempts += 1
      return true
    }, focused: { selected })
    #expect(reads == 3)
    #expect(result == !replacement)
    #expect(attempts == (replacement ? 0 : 1))
  }
}

@MainActor @Test
private func `switcher never refreshes after cancellation`() async {
  let read = Task {
    var reads = 0
    defer { #expect(reads == 1) }
    try WindowFocusTarget.readCandidates { incomplete in
      reads += 1
      incomplete = true
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
  await #expect(throws: CancellationError.self) { try await read.value }
}

@MainActor @Test
private func `switcher selection wraps and cancellation is final`() async throws {
  for rows in [[], [item(1)], [item(1), item(2), item(3)]] {
    let session = Picker(enumerate: { rows }, ownsFocus: { true })
    try await session.open()
    #expect(session.items == rows)
    #expect(session.index == (rows.isEmpty ? nil : min(1, rows.count - 1)))
    if rows.count == 3 {
      session.move(forward: false)
      session.move(forward: false)
      #expect(session.index == 2)
      session.move(forward: true)
      #expect(session.index == 0)
    }
    session.cancel()
    try await session.open()
    #expect(session.items.isEmpty && session.index == nil)
    let result = try await session.confirm(
      activate: { _ in Issue.record("Cancelled activation"); return true },
      focused: { nil },
    )
    #expect(!result)
  }
}

private enum SwitcherCase: CaseIterable {
  case reordered, gone, duplicate, reused, changedPID, relaunched, unknownLaunch, duplicateAtOpen
  case cancelledLoading, cancelledConfirming, cancelledActivating, lostFocus, lostDuringRead, rejected, wrongFocus,
       enumerationFailed
}

private struct ReadError: Error {}
@MainActor private func confirmItems(
  _ scenario: SwitcherCase, first: Picker.Item, selected: Picker.Item, session: Picker, loseFocus: () -> Void,
) throws -> [Picker.Item] {
  switch scenario {
  case .gone: return [first]
  case .duplicate: return [selected, item(2, element: 2)]
  case .reused: return [item(2, element: 2)]
  case .changedPID: return [item(2, pid: 11)]
  case .relaunched: return [item(2, launch: .distantFuture)]
  case .cancelledConfirming: session.cancel()
  case .lostDuringRead: loseFocus()
  case .enumerationFailed: throw ReadError()
  default: break
  }
  return [selected, first]
}

@MainActor @Test(arguments: SwitcherCase.allCases)
private func `switcher verifies selection before and after activation`(_ scenario: SwitcherCase) async throws {
  let first = item(1), selected = item(2)
  var ownsFocus = true
  var reads = 0
  var session: Picker!
  session = Picker(enumerate: {
    reads += 1
    if reads == 1 {
      if scenario == .cancelledLoading { session.cancel() }
      if scenario == .unknownLaunch { return [item(1, launch: nil)] }
      if scenario == .duplicateAtOpen { return [selected, selected] }
      return [first, selected]
    }
    return try confirmItems(scenario, first: first, selected: selected, session: session) { ownsFocus = false }
  }, ownsFocus: { ownsFocus })
  defer { session = nil }
  try await session.open()
  if scenario == .lostFocus { ownsFocus = false }
  var attempts: [Picker.Item] = []
  var result = false
  do {
    result = try await session.confirm(activate: { target in
      attempts.append(target)
      if scenario == .cancelledActivating { session.cancel() }
      ownsFocus = false
      return scenario != .rejected
    }, focused: { scenario == .wrongFocus ? item(2, element: 2) : selected })
    #expect(scenario != .enumerationFailed)
  } catch is ReadError {
    #expect(scenario == .enumerationFailed)
  }
  #expect(result == (scenario == .reordered))
  #expect(attempts == ([.reordered, .rejected, .wrongFocus, .cancelledActivating].contains(scenario) ? [selected] : []))
  #expect(session.items.isEmpty && session.index == nil)
  let again = try await session.confirm(
    activate: { _ in Issue.record("Repeated activation"); return true },
    focused: { selected },
  )
  #expect(!again)
}
