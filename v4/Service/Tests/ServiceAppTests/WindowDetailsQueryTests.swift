import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
@Test func `window details preserves native values without accessibility permission`() async throws {
  var sources = detailsSources()
  sources.application = { pid, fields in
    #expect(pid == 42)
    #expect(fields.contains(.isAppHidden))
    return .init(launchDate: launchDate, bundleID: "example.app", isHidden: false)
  }
  sources.spaceIDs = { id in
    #expect(id == 31)
    return []
  }

  let details = try await WindowDetailsQuery.query(31, fields: ServiceIPC.WindowField.allCases, using: sources)

  #expect(details == .init(id: 31, fields: [
    "id": .integer(31), "pid": .integer(42), "app": .string("Example"), "bundleID": .string("example.app"),
    "frame": .frame(.init(x: -10, y: 20, width: 100, height: 200)), "layer": .integer(0),
    "isOnScreen": .bool(false), "spaceIDs": .spaceIDs([]), "alpha": .number(0.75), "isAppHidden": .bool(false),
    "displayID": .null, "isMinimized": .null, "role": .null, "subrole": .null, "title": .null,
    "canMove": .null, "canResize": .null,
  ]))
}

@MainActor
@Test func `window details opts in to AX title and keeps visibility flags independent`() async throws {
  var sources = detailsSources()
  sources.isAccessibilityTrusted = { true }
  sources.application = { _, fields in
    .init(launchDate: launchDate, bundleID: nil, isHidden: fields.contains(.isAppHidden) ? true : nil)
  }
  var titleReads = 0
  sources.accessibilityValues = { id, pid, date, fields, _ in
    #expect(id == 31)
    #expect(pid == 42)
    #expect(date == launchDate)
    if fields.contains(.title) {
      titleReads += 1
      #expect(fields == [.title])
      return [.title: .string("Explicit title")]
    }
    #expect(fields == [.isMinimized])
    return [.isMinimized: .bool(false)]
  }

  let flags = try await WindowDetailsQuery.query(31, fields: [.isMinimized, .isAppHidden, .isOnScreen], using: sources)
  #expect(flags.fields == ["isMinimized": .bool(false), "isAppHidden": .bool(true), "isOnScreen": .bool(false)])
  #expect(titleReads == 0)

  let title = try await WindowDetailsQuery.query(31, fields: [.title], using: sources)
  #expect(title.fields == ["title": .string("Explicit title")])
  #expect(titleReads == 1)
}

@MainActor
@Test func `window details capabilities are opt in and distinguish false from unknown`() async throws {
  var sources = detailsSources()
  var trustChecks = 0
  sources.isAccessibilityTrusted = {
    trustChecks += 1
    return true
  }
  sources.application = { _, _ in .init(launchDate: launchDate, bundleID: nil, isHidden: nil) }
  sources.accessibilityValues = { _, _, _, fields, _ in
    #expect(fields == [.canMove, .canResize])
    return [.canMove: .bool(false)]
  }

  let native = try await WindowDetailsQuery.query(31, fields: [.pid], using: sources)
  #expect(native.fields == ["pid": .integer(42)])
  #expect(trustChecks == 0)

  let capabilities = try await WindowDetailsQuery.query(31, fields: [.canMove, .canResize], using: sources)
  #expect(capabilities.fields == ["canMove": .bool(false), "canResize": .null])
}

@MainActor
@Test func `window details keeps app hidden when launch date is unavailable`() async throws {
  var sources = detailsSources()
  sources.isAccessibilityTrusted = { true }
  sources.application = { _, _ in .init(launchDate: nil, bundleID: nil, isHidden: true) }

  let details = try await WindowDetailsQuery.query(31, fields: [.isAppHidden, .isMinimized], using: sources)
  #expect(details.fields == ["isAppHidden": .bool(true), "isMinimized": .null])
}

@Test(arguments: [1, 2, 3])
func `window details verifies identity before reading title and before returning`(_ failingCheck: Int) {
  var checks = 0
  var titleReads = 0
  let values = WindowDetailsQuery.verifiedAccessibilityValues([.title], verify: {
    checks += 1
    return checks != failingCheck
  }, read: { field in
    #expect(field == .title)
    titleReads += 1
    return .string("AX title")
  })
  #expect(values == nil)
  #expect(checks == failingCheck)
  #expect(titleReads == (failingCheck == 3 ? 1 : 0))
}

@MainActor
@Test func `window details returns native fields while timed out AX work still owns the slot`() async throws {
  let (deadline, fireDeadline) = AsyncStream<Void>.makeStream()
  let (started, signalStarted) = AsyncStream<Void>.makeStream()
  let (finished, signalFinished) = AsyncStream<Void>.makeStream()
  var release: CheckedContinuation<Void, Never>?
  var axReads = 0
  var sources = detailsSources()
  sources.isAccessibilityTrusted = { true }
  sources.application = { _, _ in .init(launchDate: launchDate, bundleID: nil, isHidden: nil) }
  sources.axWorker = .init { _ in
    for await _ in deadline { return }
  }
  sources.accessibilityValues = { _, _, _, _, _ in
    axReads += 1
    await withCheckedContinuation {
      release = $0
      signalStarted.yield(())
    }
    #expect(Task.isCancelled)
    signalFinished.yield(())
    return [.title: .string("Late AX title"), .canMove: .bool(false), .canResize: .bool(true)]
  }
  let fields: [ServiceIPC.WindowField] = [.pid, .title, .canMove, .canResize]
  let expected: [String: ServiceIPC.WindowDetails.Value] = [
    "pid": .integer(42), "title": .null, "canMove": .null, "canResize": .null,
  ]
  let first = Task { try await WindowDetailsQuery.query(31, fields: fields, using: sources) }
  for await _ in started { break }

  let concurrent = try await WindowDetailsQuery.query(31, fields: fields, using: sources)
  #expect(concurrent.fields == expected)

  fireDeadline.yield(())
  let timedOut = try await first.value
  #expect(timedOut.fields == expected)

  let stillBusy = try await WindowDetailsQuery.query(31, fields: fields, using: sources)
  #expect(stillBusy.fields == expected)
  #expect(axReads == 1)

  release?.resume()
  for await _ in finished { break }
}

@MainActor
@Test(arguments: [CGRect(x: 0, y: 0, width: -1, height: 20), CGRect(x: 0, y: 0, width: 20, height: -1)])
func `window details rejects negative frame dimensions`(_ frame: CGRect) async {
  var sources = detailsSources()
  sources.nativeRows = { _ in [detailsRow(frame: frame)] }
  await #expect(throws: ServiceIPC.Failure.windowQueryFailed) {
    try await WindowDetailsQuery.query(31, fields: [.frame], using: sources)
  }
}

@MainActor
@Test(arguments: [Double.nan, Double.infinity, -0.1, 1.1])
func `window details rejects invalid alpha`(_ alpha: Double) async throws {
  var sources = detailsSources()
  sources.nativeRows = { _ in [detailsRow(alpha: alpha)] }
  sources.isAccessibilityTrusted = {
    Issue.record("A native alpha read must not check AX trust")
    return false
  }

  let details = try await WindowDetailsQuery.query(31, fields: [.alpha], using: sources)
  #expect(details.fields == ["alpha": .null])
}

@MainActor
@Test func `window details distinguishes unknown and ambiguous native IDs`() async {
  var sources = detailsSources()
  sources.nativeRows = { _ in [] }
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await WindowDetailsQuery.query(31, fields: [.id], using: sources)
  }
  sources.nativeRows = { _ in [detailsRow(), detailsRow()] }
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await WindowDetailsQuery.query(31, fields: [.id], using: sources)
  }
  sources.nativeRows = { _ in nil }
  await #expect(throws: ServiceIPC.Failure.windowQueryFailed) {
    try await WindowDetailsQuery.query(31, fields: [.id], using: sources)
  }
}

enum WindowDetailsIdentityChange: CaseIterable {
  case windowDisappears, ownerPIDChanges, ownerPIDReused
}

@MainActor
@Test(arguments: WindowDetailsIdentityChange.allCases)
func `window details discards AX values when window identity changes`(
  _ race: WindowDetailsIdentityChange,
) async throws {
  var sources = detailsSources()
  var currentRows = [detailsRow()]
  var currentLaunchDate = launchDate
  var nativeReads = 0
  sources.nativeRows = { _ in
    nativeReads += 1
    return currentRows
  }
  sources.isAccessibilityTrusted = { true }
  sources.application = { _, _ in .init(launchDate: currentLaunchDate, bundleID: nil, isHidden: nil) }
  sources.accessibilityValues = { _, _, _, _, _ in
    await Task.yield()
    switch race {
    case .windowDisappears: currentRows = []
    case .ownerPIDChanges: currentRows = [detailsRow(pid: 99)]
    case .ownerPIDReused: currentLaunchDate += 1
    }
    return [.title: .string("Stale title"), .isMinimized: .bool(true), .canMove: .bool(false), .canResize: .bool(true)]
  }

  let details = try await WindowDetailsQuery.query(
    31, fields: [.pid, .isOnScreen, .title, .isMinimized, .canMove, .canResize], using: sources,
  )
  #expect(nativeReads == 2)
  #expect(details.fields == [
    "pid": .integer(42), "isOnScreen": .bool(false), "title": .null, "isMinimized": .null,
    "canMove": .null, "canResize": .null,
  ])
}

private let launchDate = Date(timeIntervalSinceReferenceDate: 100)

private func detailsRow(
  pid: pid_t = 42, alpha: Double = 0.75, frame: CGRect = CGRect(x: -10, y: 20, width: 100, height: 200),
) -> NSDictionary {
  [
    kCGWindowNumber as String: 31, kCGWindowOwnerPID as String: pid, kCGWindowOwnerName as String: "Example",
    kCGWindowLayer as String: 0, kCGWindowBounds as String: frame.dictionaryRepresentation,
    kCGWindowAlpha as String: alpha, kCGWindowName as String: "WindowServer title",
  ]
}

@MainActor
private func detailsSources() -> WindowDetailsQuery.Sources {
  .init(
    nativeRows: { id in
      #expect(id == 31)
      return [detailsRow()]
    },
    application: { _, _ in
      Issue.record("Unexpected running application read")
      return nil
    },
    isAccessibilityTrusted: { false },
    accessibilityValues: { _, _, _, _, _ in
      Issue.record("Unexpected AX metadata read")
      return nil
    },
    spaceIDs: { _ in
      Issue.record("Unexpected Space membership read")
      return nil
    },
  )
}
