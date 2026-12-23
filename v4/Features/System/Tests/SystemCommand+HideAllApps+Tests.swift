import Commands
import Foundation
@testable import SystemFeature
import Testing
import UserSpace

@MainActor
private func command(_ id: String, _ action: Command.Application.Action) -> Command.Application {
  Command.Application(action: action, application: .init(bundleIdentifier: id, bundleName: id, path: "/\(id).app"))
}

@MainActor
private final class Fixture {
  typealias HideAllApps = SystemFeature.Operation.HideAllApps
  static let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
  static let other = main.offsetBy(dx: -1000, dy: 0)
  var frames = [main, other]
  var apps: [HideAllApps.Application] = []
  var inventory: [HideAllApps.Window] = []
  var hidden: Set<Int32> = []
  var calls: [Int32] = []
  var pauses = 0
  var inventoryReads = 0
  var onPause: () throws -> Void = {}

  func add(
    _ pid: Int32,
    _ id: String?,
    launchDate: Date? = .distantPast,
    path: String = "/Example.app",
    regular: Bool = true,
    frame: CGRect = CGRect(x: 10, y: 10, width: 400, height: 300),
    alpha: Double = 1,
    owner: String = "Example",
    windowID: Int = 1,
  ) {
    apps.append(.init(
      pid: pid,
      launchDate: launchDate,
      bundleID: id,
      bundleURL: URL(filePath: path),
      isRegular: regular,
      isHidden: { self.hidden.contains(pid) },
      hide: { self.calls.append(pid) },
    ))
    inventory.append(.init(id: windowID, pid: pid, owner: owner, frame: frame, alpha: alpha))
  }

  func run(_ commands: [Command.Application] = [], canHide: @MainActor () -> Bool = { true }) async throws {
    let operation = HideAllApps(screens: { self.frames }, applications: { self.apps }, windows: {
      self.inventoryReads += 1
      return self.inventory.filter { !self.hidden.contains($0.pid) }
    }, ownBundleID: "self", ownPID: 99, pause: {
      self.pauses += 1
      try self.onPause()
    })
    try await operation(commands, canHide: canHide)
  }
}

@Test @MainActor func `hides only eligible apps on the last target display`() async throws {
  let fixture = Fixture()
  let other = CGRect(x: -990, y: 10, width: 400, height: 300)
  fixture.add(1, "main")
  fixture.add(2, "target", path: "/target.app", frame: other)
  fixture.add(3, "keep-open", frame: other)
  fixture.add(4, "keep-unhide", frame: other)
  fixture.add(5, "eligible", frame: other)
  fixture.add(6, "accessory", regular: false, frame: other)
  fixture.add(7, "framework", path: "/Example.app/Contents/Frameworks/Helper.app", frame: other)
  fixture.add(8, "non-app", path: "/Example", frame: other)
  fixture.add(9, "translucent", frame: other, alpha: 0.5)
  fixture.add(10, "system-window", frame: other, owner: "WindowManager")
  fixture.add(11, "tiny", frame: CGRect(x: -990, y: 10, width: 300, height: 300))
  fixture.add(12, "self", frame: other)
  fixture.add(13, "already-hidden", frame: other)
  fixture.add(14, "invalid-window", frame: other, windowID: 0)
  fixture.add(99, nil, frame: other)
  fixture.hidden = [13]
  fixture.onPause = { [weak fixture] in fixture?.hidden.insert(5) }

  try await fixture.run([command("keep-open", .open), command("keep-unhide", .unhide), command("target", .close)])

  #expect(fixture.calls == [5])
  #expect(fixture.pauses == 1) // Protected or unrelated windows do not hold up completion.
}

@Test(arguments: [true, false])
@MainActor func `finder is hidden first only for unhide only workflows`(unhideOnly: Bool) async throws {
  let fixture = Fixture()
  fixture.add(1, "other")
  fixture.add(2, "com.apple.finder", frame: .zero)
  fixture.add(3, "target", path: "/target.app")
  fixture.onPause = { [weak fixture] in fixture?.hidden.insert(1) }

  try await fixture.run([command("target", unhideOnly ? .unhide : .open)])

  #expect(fixture.calls == (unhideOnly ? [2, 1] : [1]))
}

@Test(arguments: ["duplicate", "moved", "substituted"])
@MainActor func `unverified target stops before Finder or display effects`(_ scenario: String) async {
  let fixture = Fixture()
  fixture.add(1, "com.apple.finder")
  fixture.add(2, "other")
  switch scenario {
  case "duplicate":
    fixture.add(3, "target", path: "/target.app", frame: Fixture.other)
    fixture.add(4, "target", path: "/target.app")
  case "moved": fixture.add(3, "target", path: "/Moved.app")
  default: fixture.add(3, "replacement", path: "/target.app")
  }
  await #expect(throws: SystemCommand.ExecutionError.unverifiedHideTarget) {
    try await fixture.run([command("target", .unhide)])
  }
  #expect(fixture.calls.isEmpty)
  #expect(fixture.inventoryReads == 0)
}

@Test @MainActor func `an unopened target keeps the main display without hiding other displays`() async throws {
  let fixture = Fixture()
  fixture.add(1, "main")
  fixture.add(2, "other", frame: Fixture.other)
  fixture.onPause = { [weak fixture] in fixture?.hidden.insert(1) }
  try await fixture.run([command("not-running", .open)])
  #expect(fixture.calls == [1])
}

@Test @MainActor func `hide all apps is A no op without screens and bounds unsuccessful hides`() async throws {
  let fixture = Fixture()
  fixture.add(1, "other")
  fixture.frames = []
  try await fixture.run([command("target", .unhide)])
  #expect(fixture.calls.isEmpty)
  #expect(fixture.inventoryReads == 0)

  fixture.frames = [Fixture.main]
  try await fixture.run()
  #expect(fixture.calls == [1])
  #expect(fixture.pauses == 110)
}

@Test(arguments: ["target", "next", "removed", "duplicate", "appeared", "finalWait"])
@MainActor func `process changes during a wait stop the hide plan`(_ change: String) async {
  let fixture = Fixture()
  if change != "appeared" { fixture.add(1, "target", path: "/target.app") }
  fixture.add(2, "first")
  fixture.add(3, "second")
  fixture.onPause = { [weak fixture] in
    guard let fixture else { return }

    if change == "finalWait", fixture.pauses <= 20 { return }
    switch change {
    case "next":
      fixture.apps.removeAll { $0.pid == 3 }
      fixture.add(3, "second", launchDate: .distantFuture)
    case "removed": fixture.apps.removeAll { $0.pid == 1 }
    case "duplicate", "appeared": fixture.add(4, "target", path: "/target.app")
    default:
      fixture.apps.removeAll { $0.pid == 1 }
      fixture.add(1, "target", launchDate: .distantFuture, path: "/target.app")
    }
  }
  await #expect(throws: SystemCommand.ExecutionError.unverifiedHideTarget) {
    try await fixture.run([command("target", .open)])
  }
  #expect(fixture.calls == (change == "finalWait" ? [2, 3] : [2]))
  #expect(fixture.pauses == (change == "finalWait" ? 21 : 1))
}

@Test @MainActor func `missing process identity blocks Finder before any effects`() async {
  let fixture = Fixture()
  fixture.add(1, "com.apple.finder")
  fixture.add(2, "other", launchDate: nil)
  await #expect(throws: SystemCommand.ExecutionError.unverifiedHideTarget) {
    try await fixture.run([command("target", .unhide)])
  }
  #expect(fixture.calls.isEmpty)
}

@Test(arguments: ["eligible", "protected", "otherDisplay"])
@MainActor func `only eligible Podcasts blocks the entire hide plan`(_ scenario: String) async throws {
  let fixture = Fixture()
  fixture.add(1, "com.apple.finder")
  fixture.add(2, "other")
  fixture.add(3, "com.apple.podcasts", path: "/com.apple.podcasts.app",
              frame: scenario == "otherDisplay" ? Fixture.other : Fixture.main)
  fixture.onPause = { [weak fixture] in fixture?.hidden.insert(2) }
  if scenario == "eligible" {
    await #expect(throws: SystemCommand.ExecutionError.unsupportedPodcastsHide) {
      try await fixture.run([command("target", .unhide)])
    }
    #expect(fixture.calls.isEmpty)
  } else {
    try await fixture.run([command(scenario == "protected" ? "com.apple.podcasts" : "target", .unhide)])
    #expect(fixture.calls == [1, 2])
  }
}

@Test @MainActor func `cancellation during hide wait does not hide the next app`() async {
  let fixture = Fixture()
  fixture.add(1, "first")
  fixture.add(2, "second")
  fixture.onPause = {
    withUnsafeCurrentTask { $0?.cancel() }
  }
  let task = Task { @MainActor in try await fixture.run() }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(fixture.calls == [1])
}

@Test @MainActor func `hide stops when the protected app loses focus`() async throws {
  let fixture = Fixture()
  fixture.add(1, "target", path: "/target.app")
  fixture.add(2, "first")
  fixture.add(3, "second")
  var targetIsActive = true
  fixture.onPause = { targetIsActive = false }

  try await fixture.run([command("target", .open)], canHide: { targetIsActive })

  #expect(fixture.calls == [2])
  #expect(fixture.pauses == 1)
}

@Test @MainActor func `dispatches hide all apps with ordered workflow context`() async throws {
  let action = try JSONDecoder().decode(SystemCommand.Action.self, from: Data(#""hideAllApps""#.utf8))
  var requests: [[String]] = []
  let executor = SystemCommand.Executor(
    sendDockNotification: { _ in Issue.record("Unexpected Dock notification") },
    previousApplication: {
      Issue.record("Unexpected snapshot")
      return (nil, UserSpace.Snapshot(apps: .init()))
    },
    openApplication: { _, _, _ in Issue.record("Unexpected application open") },
    hideAllApps: { requests.append($0.map(\.application.bundleIdentifier)) },
  )
  #expect(try await executor
    .run(action, workflowApplications: [command("first", .open), command("last", .hide)]) == .invoked)
  #expect(requests == [["first", "last"]])
}
