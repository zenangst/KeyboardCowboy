import AppKit
import Carbon
import Configuration
import Foundation
import os
@testable import ServiceApp
import ServiceIPC
import Testing

@Test func `drag diagnostic roles exclude application defined strings`() {
  #expect(WindowFocusTarget.diagnosticRole("AXTextArea") == "AXTextArea")
  #expect(WindowFocusTarget.diagnosticRole("AXGroup: private title") == "other")
}

@Test func `gesture drag rejects controls and actionable groups`() {
  #expect(WindowFocusTarget.isDragBackground(role: "AXGroup", actions: []))
  #expect(WindowFocusTarget.isDragBackground(role: "AXGroup", actions: ["AXShowMenu", "AXScrollToVisible"]))
  #expect(!WindowFocusTarget.isDragBackground(role: "AXGroup", actions: ["AXScrollToVisible", "AXPress"]))
  #expect(!WindowFocusTarget.isDragBackground(role: "AXGroup", actions: ["unknown"]))
  #expect(!WindowFocusTarget.isDragBackground(role: "AXGroup", actions: ["AXPress"]))
  #expect(!WindowFocusTarget.isDragBackground(role: "AXButton", actions: []))
  #expect(!WindowFocusTarget.isDragBackground(role: "AXTextField", actions: []))
}

@Test func `previous app tracks distinct activations without window history`() {
  var history = PreviousWindowFocus.ApplicationHistory()
  let editor = PreviousWindowFocus.ApplicationHistory.Entry(bundleID: "com.example.editor", pid: 11, launchDate: Date())
  let browser = PreviousWindowFocus.ApplicationHistory.Entry(
    bundleID: "com.example.browser",
    pid: 22,
    launchDate: Date(),
  )
  #expect(history.previous == nil)
  history.record(editor)
  history.record(editor)
  #expect(history.previous == nil)
  history.record(browser)
  history.record(browser)
  #expect(history.previous?.bundleID == editor.bundleID)
  #expect(history.previous?.pid == editor.pid)
  #expect(history.previous?.launchDate == editor.launchDate)
  history.record(editor)
  #expect(history.previous?.bundleID == browser.bundleID)
}

@Test func `a matching predecessor does not prove uninterrupted application ownership`() {
  typealias History = PreviousWindowFocus.ApplicationHistory
  let origin = History.Entry(bundleID: "example.source", pid: 1, launchDate: .distantPast)
  let editor = History.Entry(bundleID: "example.editor", pid: 2, launchDate: .distantPast)
  let other = History.Entry(bundleID: "example.other", pid: 3, launchDate: .distantPast)
  var history = History()
  history.record(origin)
  history.record(editor)
  #expect(history.previous == origin)
  history.record(other)
  history.record(editor)
  #expect(history.previous == other)
  history.record(origin)
  history.record(editor)
  #expect(history.previous == origin)
  history.record(.init(bundleID: origin.bundleID, pid: origin.pid, launchDate: .distantFuture))
  history.record(editor)
  #expect(history.previous != origin)
}

@Test func `previous window history toggles between distinct windows in the same app`() {
  let launch = Date()
  let a = PreviousWindowFocus.Window(id: 10, pid: 42, launchDate: launch)
  let b = PreviousWindowFocus.Window(id: 11, pid: 42, launchDate: launch)
  var history = PreviousWindowFocus.History()
  history.record(a)
  history.record(a)
  #expect(history.previous == nil)
  history.record(b)
  history.record(b)
  #expect(history.previous == a)
  history.record(a)
  #expect(history.previous == b)
}

@Test(.enabled(if: !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty))
func `undated window identity requires the captured running application`() throws {
  let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
  let target = WindowFocusTarget(id: 10, pid: app.processIdentifier, launchDate: nil, undatedApplication: app)
  #expect(target.matches(app))
  #expect(target.replacingWindow(with: 11).matches(app))
  #expect(!WindowFocusTarget(id: 10, pid: app.processIdentifier, launchDate: nil).matches(app))
}

@Test func `application window history is recent bounded and resets on relaunch`() throws {
  let launch = Date()
  var history = PreviousWindowFocus.AppHistory()
  for id in 1 ... 10 {
    history.record(.init(id: UInt32(id), pid: 42, launchDate: launch))
  }
  #expect(history.windows.map(\.id) == [10, 9, 8, 7, 6, 5, 4, 3])
  let previous = try #require(history.windows.last)
  history.record(previous)
  history.record(previous)
  #expect(history.windows.map(\.id) == [3, 10, 9, 8, 7, 6, 5, 4])
  let relaunched = PreviousWindowFocus.Window(id: 11, pid: 42, launchDate: launch.addingTimeInterval(1))
  history.record(relaunched)
  #expect(history.windows == [relaunched])
}

extension ImportedExecutableDispatchTests {
  @Test(arguments: [true, false], [false, true])
  func `approved executable records the middle focus`(middleIsVerifiable: Bool, native: Bool) async throws {
    let fixture = try await Fixture(chords: [("l", kVK_ANSI_L)], scenario: .plain, native: native)
    defer { fixture.remove() }
    let review = try #require(fixture.approve()["l"])
    let first = fixture.app
    let middle = FocusApplication(pid: 43, launched: nil)
    let last = FocusApplication(pid: 44, launched: .distantPast)
    let foreground = OSAllocatedUnfairLock(initialState: first as NSRunningApplication)
    let history = PreviousWindowFocus(frontmostApplication: { foreground.withLock { $0 } }, readFocused: { app in
      guard let app, app != middle || middleIsVerifiable else { return nil }

      return focusWindow(of: app)
    })
    let runner = fixture.runner(
      frontmost: { foreground.withLock { $0 } }, previousWindowFocus: history, onLaunch: {
        foreground.withLock { $0 = $0 == first ? middle : last }
      },
    )
    defer { runner.stop() }

    let hadPrevious = try await history.switchToPrevious { _ in false }
    #expect(!hadPrevious)
    for app in [first, middle] as [NSRunningApplication] {
      // The injected executable moves focus before the runner's existing post-launch source check.
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await fixture.run("l", on: runner, review: review, app: app)
      }
    }
    #expect(fixture.recorder.effects == [fixture.path("l"), fixture.path("l")])

    var attempts: [CGWindowID] = []
    let switched = try await history.switchToPrevious { window in
      attempts.append(window.id)
      foreground.withLock { $0 = middle }
      return true
    }
    #expect(switched == middleIsVerifiable)
    #expect(attempts == (middleIsVerifiable ? [43] : []))
    guard middleIsVerifiable, attempts == [43] else { return }

    let toggled = try await history.switchToPrevious { window in
      attempts.append(window.id)
      foreground.withLock { $0 = last }
      return true
    }
    #expect(toggled)
    #expect(attempts == [43, 44])
  }

  @Test(arguments: [false, true])
  func `revoking during the outgoing focus read blocks launch and history changes`(native: Bool) async throws {
    let fixture = try await Fixture(chords: [("l", kVK_ANSI_L)], scenario: .plain, native: native)
    defer { fixture.remove() }
    let review = try #require(fixture.approve()["l"])
    let app = fixture.app
    let history = PreviousWindowFocus(frontmostApplication: { app }, readFocused: { _ in
      try InlineShellApproval.revoke(review, at: fixture.location)
      return focusWindow(of: app)
    })
    let runner = fixture.runner(previousWindowFocus: history)
    defer { runner.stop() }

    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await fixture.run("l", on: runner, review: review, app: app)
    }
    #expect(fixture.recorder.effects.isEmpty)
    #expect(history.recentWindows(in: app).isEmpty)
  }
}

@Test @MainActor func `an outgoing checkpoint supersedes a delayed observer without reordering history`() async throws {
  let first = FocusApplication(pid: 42, launched: .distantPast)
  let middle = FocusApplication(pid: 43, launched: nil)
  let last = FocusApplication(pid: 44, launched: .distantPast)
  let reader = FocusReadFixture(first)
  let history = PreviousWindowFocus(frontmostApplication: { reader.foreground }, readFocused: reader.read)

  try await history.captureOutgoingWindow(from: .init(application: first), validate: {})
  reader.delayedApp = first
  let observation = try #require(history.captureFocus(of: first))
  var iterator = reader.reads.stream.makeAsyncIterator()
  let pending = try #require(await iterator.next())
  reader.foreground = middle
  do {
    defer { pending.resume(returning: focusWindow(of: first)) }
    try await history.captureOutgoingWindow(from: .init(application: middle), validate: {})
  }
  await observation.value

  reader.foreground = last
  let switched = try await history.switchToPrevious { window in
    #expect(window == focusWindow(of: middle))
    return true
  }
  #expect(switched)
}

@Test @MainActor func `outgoing checkpoint rechecks focus when an observer supersedes its read`() async throws {
  let middle = FocusApplication(pid: 43, launched: nil)
  let last = FocusApplication(pid: 44, launched: .distantPast)
  let reader = FocusReadFixture(middle)
  reader.delayedApp = middle
  let history = PreviousWindowFocus(frontmostApplication: { reader.foreground }, readFocused: reader.read)
  let outgoing = Task {
    defer { reader.reads.continuation.finish() }
    try await history.captureOutgoingWindow(from: .init(application: middle), validate: {})
  }

  var iterator = reader.reads.stream.makeAsyncIterator()
  let original = try #require(await iterator.next())
  let observer = try #require(history.captureFocus(of: middle))
  let pending = try #require(await iterator.next())
  let fresh = focusWindow(of: middle)
  do {
    defer { pending.resume(returning: fresh) }
    original.resume(returning: fresh.replacingWindow(with: 90))
    let recheck = try #require(await iterator.next())
    recheck.resume(returning: fresh)
    try await outgoing.value
  }
  await observer.value

  reader.foreground = last
  let switched = try await history.switchToPrevious { window in
    #expect(window == fresh)
    return true
  }
  #expect(switched)
}

@Test(arguments: [true, false])
@MainActor func `toggle rechecks its source while an observer read is pending`(validRecheck: Bool) async throws {
  let previous = FocusApplication(pid: 43, launched: nil)
  let current = FocusApplication(pid: 44, launched: .distantPast)
  let reader = FocusReadFixture(previous)
  let history = PreviousWindowFocus(frontmostApplication: { reader.foreground }, readFocused: reader.read)
  try await history.captureOutgoingWindow(from: .init(application: previous), validate: {})
  reader.foreground = current
  reader.delayedApp = current
  var attempts: [WindowFocusTarget] = []
  let toggle = Task {
    defer { reader.reads.continuation.finish() }
    return try await history.switchToPrevious { window in
      attempts.append(window)
      return true
    }
  }

  var iterator = reader.reads.stream.makeAsyncIterator()
  let original = try #require(await iterator.next())
  let observer = try #require(history.captureFocus(of: current))
  let pending = try #require(await iterator.next())
  let source = focusWindow(of: current)
  original.resume(returning: source)
  let switched: Bool
  do {
    defer {
      observer.cancel()
      pending.resume(returning: source)
    }
    if let recheck = await iterator.next() {
      recheck.resume(returning: validRecheck ? source : focusWindow(of: previous))
    }
    switched = try await toggle.value
  }
  await observer.value
  #expect(switched == validRecheck)
  #expect(attempts == (validRecheck ? [focusWindow(of: previous)] : []))
}

private enum ToggleRecheck: CaseIterable {
  case valid, wrongOwner, superseded
}

@Test(arguments: ToggleRecheck.allCases)
@MainActor
private func `toggle rechecks when its sample disagrees with the observer`(recheck: ToggleRecheck) async throws {
  let app = FocusApplication(pid: 44, launched: .distantPast)
  let reader = FocusReadFixture(app)
  let history = PreviousWindowFocus(frontmostApplication: { reader.foreground }, readFocused: reader.read)
  let first = focusWindow(of: app)
  let second = first.replacingWindow(with: 90)
  try await history.captureOutgoingWindow(from: .init(application: app), validate: {})
  reader.delayedApp = app
  var attempts: [WindowFocusTarget] = []
  let toggle = Task {
    defer { reader.reads.continuation.finish() }
    return try await history.switchToPrevious { window in
      attempts.append(window)
      return true
    }
  }

  var iterator = reader.reads.stream.makeAsyncIterator()
  let original = try #require(await iterator.next())
  let observer = try #require(history.captureFocus(of: app))
  let observed = try #require(await iterator.next())
  observed.resume(returning: second)
  await observer.value
  original.resume(returning: first)

  let retry = await iterator.next()
  #expect(retry != nil)
  if let retry {
    switch recheck {
    case .valid:
      retry.resume(returning: second)
    case .wrongOwner:
      retry.resume(returning: focusWindow(of: FocusApplication(pid: 45, launched: .distantPast)))
    case .superseded:
      let newerObserver = try #require(history.captureFocus(of: app))
      let latest = try #require(await iterator.next())
      latest.resume(returning: second.replacingWindow(with: 91))
      await newerObserver.value
      retry.resume(returning: second)
    }
    if let unexpectedRead = await iterator.next() {
      unexpectedRead.resume(returning: nil)
      Issue.record("Toggle reread the source more than once")
    }
  }
  #expect(try await toggle.value == (recheck == .valid))
  #expect(attempts == (recheck == .valid ? [first] : []))
}

@MainActor
private final class FocusReadFixture {
  let reads = AsyncStream<CheckedContinuation<WindowFocusTarget?, Never>>.makeStream()
  var foreground: NSRunningApplication
  var delayedApp: NSRunningApplication?

  init(_ foreground: NSRunningApplication) { self.foreground = foreground }

  func read(_ app: NSRunningApplication?) async -> WindowFocusTarget? {
    guard let app else { return nil }

    if app == delayedApp {
      return await withCheckedContinuation {
        reads.continuation.yield($0)
      }
    }
    return focusWindow(of: app)
  }
}

private final class FocusApplication: NSRunningApplication, @unchecked Sendable {
  let pid: pid_t
  let launched: Date?

  init(pid: pid_t, launched: Date?) {
    self.pid = pid
    self.launched = launched
    super.init()
  }

  override var processIdentifier: pid_t { pid }
  override var bundleIdentifier: String? { "com.example.Focus.\(pid)" }
  override var launchDate: Date? { launched }
  override var isTerminated: Bool { false }
  override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
}

private func focusWindow(of app: NSRunningApplication) -> WindowFocusTarget {
  .init(
    id: UInt32(app.processIdentifier), pid: app.processIdentifier, launchDate: app.launchDate,
    undatedApplication: app.launchDate == nil ? app : nil,
  )
}
