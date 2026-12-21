import AppKit
import Foundation
@testable import ServiceApp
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
