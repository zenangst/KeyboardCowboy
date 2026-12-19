import CoreGraphics
import Foundation
import Testing
@testable import WindowFeature

@Test @MainActor func `previous window in app uses observed history through execute`() async throws {
  var focused: CGWindowID? = 10
  var commands: [WindowFocus.AppCycleCommand] = []
  var receivedHistory: WindowFocus.History?
  let launch = Date(timeIntervalSince1970: 1)
  let executor = WindowFocus.AppCycleExecutor(operation: { command, _, history, _ in
    commands.append(command)
    receivedHistory = history
    focused = 30
    return true
  })

  #expect(try await executor.execute(
    .nextWindowInApp, in: 42, launchDate: launch, focusedWindowID: { focused }, isAppActive: { true },
  ))
  focused = 30
  #expect(try await executor.execute(
    .previousWindowInApp, in: 42, launchDate: launch, focusedWindowID: { focused }, isAppActive: { true },
  ))
  #expect(commands == [.nextWindowInApp, .previousWindowInApp])
  #expect(receivedHistory?.current == 30)
  #expect(receivedHistory?.previous == 10)
}

@Test @MainActor func `previous window in app falls back without matching history`() async throws {
  var focused: CGWindowID? = 30
  var receivedHistory: WindowFocus.History?
  let executor = WindowFocus.AppCycleExecutor(operation: { _, _, history, _ in
    receivedHistory = history
    return true
  })

  #expect(try await executor.execute(
    .previousWindowInApp, in: 42, launchDate: Date(), focusedWindowID: { focused }, isAppActive: { true },
  ))
  #expect(receivedHistory == nil)

  focused = nil
  #expect(try await !executor.execute(
    .previousWindowInApp, in: 42, launchDate: Date(), focusedWindowID: { focused }, isAppActive: { true },
  ))
}

@Test @MainActor func `app cycle history cannot cross a relaunch or external focus change`() async throws {
  var focused: CGWindowID? = 10
  let launch = Date(timeIntervalSince1970: 1)
  var receivedHistory: WindowFocus.History?
  let executor = WindowFocus.AppCycleExecutor(operation: { _, _, history, _ in
    receivedHistory = history
    focused = 20
    return true
  })

  #expect(try await executor.execute(
    .nextWindowInApp, in: 42, launchDate: launch, focusedWindowID: { focused }, isAppActive: { true },
  ))
  focused = 30
  #expect(try await executor.execute(
    .previousWindowInApp, in: 42, launchDate: launch, focusedWindowID: { focused }, isAppActive: { true },
  ))
  #expect(receivedHistory == nil)
  #expect(try await executor.execute(
    .previousWindowInApp, in: 42, launchDate: launch.addingTimeInterval(1), focusedWindowID: { focused }, isAppActive: { true },
  ))
  #expect(receivedHistory == nil)
}
