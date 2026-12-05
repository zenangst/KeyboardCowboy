import Foundation
@testable import ServiceApp
import Testing

@Test func previousAppTracksDistinctActivationsWithoutWindowHistory() {
  var history = PreviousWindowFocus.ApplicationHistory()
  #expect(history.previous == nil)
  history.record("com.example.editor")
  history.record("com.example.editor")
  #expect(history.previous == nil)
  history.record("com.example.browser")
  history.record("com.example.browser")
  #expect(history.previous == "com.example.editor")
  history.record("com.example.editor")
  #expect(history.previous == "com.example.browser")
}

@Test func previousWindowHistoryTogglesBetweenDistinctWindowsInTheSameApp() {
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

@Test func applicationWindowHistoryIsRecentBoundedAndResetsOnRelaunch() throws {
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
