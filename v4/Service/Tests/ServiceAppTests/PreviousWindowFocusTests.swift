import Foundation
@testable import ServiceApp
import Testing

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
