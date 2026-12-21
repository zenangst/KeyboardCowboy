#if DEBUG
  import AppKit
  @testable import ApplicationSystem
  import Testing
  @testable import UserSpace

  @Test @MainActor func `snapshot captures frontmost and supplied history`() {
    let frontmost = ApplicationSystem.RunningApplication(.testing(.init("example.front")))
    let previous = UserSpace.Application(
      bundleIdentifier: .init("example.previous"),
      runningApplication: .init(.testing(.init("example.previous"))),
    )

    UserSpace.Testing.$mock.withValue(.init(frontmostApplication: frontmost)) {
      let snapshot = UserSpace(.testing).takeSnapshot(previous: previous)
      #expect(snapshot.apps.frontMost?.bundleIdentifier == .init("example.front"))
      #expect(snapshot.apps.previous?.bundleIdentifier == .init("example.previous"))
    }
  }

  @Test @MainActor func `snapshot handles missing and terminated applications`() {
    let previous = UserSpace.Application(
      bundleIdentifier: .init("example.previous"),
      runningApplication: .init(.testing(.init("example.previous"))),
    )
    let frontmost = ApplicationSystem.RunningApplication(.testing(.init("example.front")))

    UserSpace.Testing.$mock.withValue(.init()) {
      let snapshot = UserSpace(.testing).takeSnapshot()
      #expect(snapshot.apps.frontMost == nil)
      #expect(snapshot.apps.previous == nil)
    }
    UserSpace.Testing.$mock.withValue(.init(frontmostApplication: frontmost)) {
      ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(isTerminated: true)) {
        let snapshot = UserSpace(.testing).takeSnapshot(previous: previous)
        #expect(snapshot.apps.frontMost == nil)
        #expect(snapshot.apps.previous == nil)
      }
    }
  }

  @Test @MainActor func `snapshot refresh tracks application instances`() {
    let first = ApplicationSystem.RunningApplication(.testing(.init("example.app")))
    let second = ApplicationSystem.RunningApplication(.testing(.init("example.app")))
    let oldPrevious = ApplicationSystem.RunningApplication(.testing(.init("example.previous")))
    let snapshot = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: .init("example.app"), runningApplication: first),
      previous: .init(bundleIdentifier: .init("example.previous"), runningApplication: oldPrevious),
    ))

    let unchanged = snapshot.refreshing(frontmost: first)
    #expect(unchanged.apps.previous?.runningApplication === oldPrevious)
    let changed = unchanged.refreshing(frontmost: second)
    #expect(changed.apps.frontMost?.runningApplication === second)
    #expect(changed.apps.previous?.runningApplication === first)
    #expect(snapshot.apps.frontMost?.runningApplication === first)
    let missing = changed.refreshing(frontmost: nil)
    #expect(missing.apps.frontMost == nil)
    #expect(missing.apps.previous?.runningApplication === second)
  }

  @Test @MainActor func `snapshot refresh retains history across unavailable frontmost`() {
    let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
    let previous = ApplicationSystem.RunningApplication(.testing(.init("example.previous")))
    let other = ApplicationSystem.RunningApplication(.testing(.init("example.other")))
    let snapshot = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: .init("example.first"), runningApplication: first),
      previous: .init(bundleIdentifier: .init("example.previous"), runningApplication: previous),
    ))

    let missing = snapshot.refreshing(frontmost: nil).refreshing(frontmost: nil)
    #expect(missing.apps.frontMost == nil)
    #expect(missing.apps.previous?.runningApplication === first)
    let returned = missing.refreshing(frontmost: first)
    #expect(returned.apps.frontMost?.runningApplication === first)
    #expect(returned.apps.previous?.runningApplication === previous)
    let changed = missing.refreshing(frontmost: other)
    #expect(changed.apps.frontMost?.runningApplication === other)
    #expect(changed.apps.previous?.runningApplication === first)

    ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(onIsTerminated: { $0 === first })) {
      let filtered = missing.refreshing(frontmost: nil)
      #expect(filtered.apps.previous?.runningApplication === previous)
      let changed = filtered.refreshing(frontmost: other)
      #expect(changed.apps.previous?.runningApplication === previous)
    }
  }

  @Test @MainActor func `snapshot tracks activation history and removes terminated entries`() {
    let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
    let second = ApplicationSystem.RunningApplication(.testing(.init("example.second")))
    let current = ApplicationSystem.RunningApplication(.testing(.init("example.current")))
    let userSpace = UserSpace(.testing)
    userSpace.recordActivation(first)
    userSpace.recordActivation(second)
    userSpace.recordActivation(current)

    UserSpace.Testing.$mock.withValue(.init(frontmostApplication: current)) {
      let snapshot = userSpace.takeSnapshot()
      #expect(snapshot.apps.frontMost?.runningApplication === current)
      #expect(snapshot.apps.previous?.runningApplication === second)
      let repeated = userSpace.takeSnapshot()
      #expect(repeated.apps.previous?.runningApplication === second)

      ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(onIsTerminated: { $0 === second })) {
        let filtered = userSpace.takeSnapshot()
        #expect(filtered.apps.frontMost?.runningApplication === current)
        #expect(filtered.apps.previous?.runningApplication === first)
      }
    }
  }

  @Test @MainActor func `snapshots track observed frontmost transitions`() {
    let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
    let second = ApplicationSystem.RunningApplication(.testing(.init("example.second")))
    let userSpace = UserSpace(.testing)

    UserSpace.Testing.$mock.withValue(.init(frontmostApplication: first)) {
      let snapshot = userSpace.takeSnapshot()
      #expect(snapshot.apps.frontMost?.runningApplication === first)
      #expect(snapshot.apps.previous == nil)
    }
    UserSpace.Testing.$mock.withValue(.init(frontmostApplication: second)) {
      let snapshot = userSpace.takeSnapshot()
      #expect(snapshot.apps.frontMost?.runningApplication === second)
      #expect(snapshot.apps.previous?.runningApplication === first)
    }
    UserSpace.Testing.$mock.withValue(.init(frontmostApplication: first)) {
      let snapshot = userSpace.takeSnapshot()
      #expect(snapshot.apps.frontMost?.runningApplication === first)
      #expect(snapshot.apps.previous?.runningApplication === second)
    }
  }

  @Test @MainActor func `snapshot uses recent history when frontmost is unavailable`() {
    let previous = ApplicationSystem.RunningApplication(.testing(.init("example.previous")))
    let userSpace = UserSpace(.testing)
    userSpace.recordActivation(previous)
    UserSpace.Testing.$mock.withValue(.init()) {
      let snapshot = userSpace.takeSnapshot()
      #expect(snapshot.apps.frontMost == nil)
      #expect(snapshot.apps.previous?.runningApplication === previous)
    }
  }

  @Test @MainActor func `snapshot refresh filters independently terminated history`() {
    let current = ApplicationSystem.RunningApplication(.testing(.init("example.current")))
    let previous = ApplicationSystem.RunningApplication(.testing(.init("example.previous")))
    let snapshot = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: .init("example.current"), runningApplication: current),
      previous: .init(bundleIdentifier: .init("example.previous"), runningApplication: previous),
    ))

    ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(onIsTerminated: { $0 === previous })) {
      let refreshed = snapshot.refreshing(frontmost: current)
      #expect(refreshed.apps.frontMost?.runningApplication === current)
      #expect(refreshed.apps.previous == nil)
    }
  }

  @Test @MainActor func `snapshot refresh does not reuse current app as previous after termination`() {
    let closed = ApplicationSystem.RunningApplication(.testing(.init("example.closed")))
    let current = ApplicationSystem.RunningApplication(.testing(.init("example.current")))
    let snapshot = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: .init("example.closed"), runningApplication: closed),
      previous: .init(bundleIdentifier: .init("example.current"), runningApplication: current),
    ))

    ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(onIsTerminated: { $0 === closed })) {
      let updated = snapshot.refreshing(frontmost: current)
      #expect(updated.apps.frontMost?.runningApplication === current)
      #expect(updated.apps.previous == nil)
    }
  }

  @Test @MainActor func `production snapshot never uses testing application`() {
    let snapshot = UserSpace(.production).takeSnapshot()
    if let application = snapshot.apps.frontMost?.runningApplication {
      guard case .production = application.mode else {
        Issue.record("Production snapshot contained a testing application")
        return
      }
    }
    if let application = snapshot.apps.previous?.runningApplication {
      guard case .production = application.mode else {
        Issue.record("Production history contained a testing application")
        return
      }
    }
  }
#endif
