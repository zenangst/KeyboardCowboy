#if DEBUG
  @testable import AppleScriptRuntime
  @testable import ApplicationsFeature
  @testable import ApplicationSystem
  import Commands
  import Foundation
  import Testing
  import UserSpace

  private struct WaitPathTrace: Sendable {
    let stream: AsyncStream<String>
    let continuation: AsyncStream<String>.Continuation

    init() {
      (stream, continuation) = AsyncStream<String>.makeStream()
    }

    func record(_ event: String) { continuation.yield(event) }

    func finish() async -> [String] {
      continuation.finish()
      var events: [String] = []
      for await event in stream { events.append(event) }
      return events
    }
  }

  private enum WaitPathError: Error { case reopenFailed }

  private func waitPathCommand(
    identifier: String = "example.target", name: String = "Target",
  ) throws -> Command.Application {
    let fixture = #"""
    {"application":{"bundleIdentifier":"\#(identifier)","bundleName":"\#(name)","path":"/Applications/\#(name).app"},\#
    "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"wait-parity","name":"Open","enabled":true}}
    """#
    return try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  }

  @Test(arguments: ["reopen", "no-window", "failed-reopen", "rejected"])
  @MainActor func `wait path frontmost reopen and fallback`(route: String) async throws {
    let command = try waitPathCommand()
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let initial = UserSpace.Snapshot(apps: .init())
    let trace = WaitPathTrace()
    let wait = Operation.Wait(.testing, retries: 2, pollingInterval: .milliseconds(13), sleep: { duration in
      #expect(duration == .milliseconds(13))
      trace.record("poll sleep")
    })
    let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: {
      trace.record("owners")
      return route == "no-window" ? [] : ["Target"]
    }, willExecute: { _ in trace.record("hook") })

    try await Application.Workspace.Testing.$mock.withValue(.init(
      frontmostApplication: target,
      openApplication: { url, _ in
        #expect(url.path() == "/Applications/Target.app")
        trace.record("reopen")
        if route == "failed-reopen" { throw WaitPathError.reopenFailed }
        return target
      },
    )) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { from, options in
          #expect(from === target)
          #expect(options == [.activateAllWindows])
          trace.record("activate")
          return route != "rejected"
        },
        isFinishedLaunching: { trace.record("finished false"); return false },
        runningApplicationsLookup: { requested in
          #expect(requested == identifier)
          trace.record("lookup")
          return [target]
        },
      )) {
        try await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
          trace.record("fallback")
          return nil
        })) {
          let result = try await executor.execute(command, cgEventType: nil, snapshot: initial)
          #expect(result !== initial)
          #expect(result.apps.frontMost?.runningApplication === target)
        }
      }
    }
    await checkReopen(trace, route: route)
  }

  @Test(arguments: ["foreground", "background", "backgroundPeek"], [false, true])
  @MainActor func `guarded press skips running targets`(route: String, running: Bool) async throws {
    var command = try waitPathCommand()
    command.action = route == "backgroundPeek" ? .peek : .open
    command.modifiers = [.onlyIfNotRunning]
    if route != "foreground" { command.modifiers.insert(.background) }
    let target = ApplicationSystem.RunningApplication(.testing(.init("example.target")))
    let trace = WaitPathTrace()
    let wait = Operation.Wait(.testing, retries: 1, finalSleepDuration: .zero, sleep: { _ in })
    let executor = Application.Executor(.testing, wait: wait, peekRelease: { _ in
      Issue.record("A mixed workflow must not synthesize a peek release")
      return .none
    })
    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, configuration in
      #expect(configuration.activates == (route == "foreground"))
      trace.record("launch")
      return target
    })) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        isFinishedLaunching: { true },
        runningApplicationsLookup: { _ in running ? [target] : [] },
      )) {
        _ = try await executor.execute(command, cgEventType: .keyDown, snapshot: .init(apps: .init()))
      }
    }
    #expect(await trace.finish() == (running ? [] : ["launch"]))
  }

  @Test(arguments: 0 ..< 8)
  @MainActor func `mixed launch order skips each running target`(_ mask: Int) async throws {
    let trace = WaitPathTrace()
    let executor = Application.Executor(.testing, wait: Operation.Wait(.testing, retries: 1, sleep: { _ in }))
    let names = ["first", "second", "background"]
    let running = Set(names.enumerated().compactMap { mask & (1 << $0.offset) != 0 ? $0.element : nil })
    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { url, configuration in
      let name = url.deletingPathExtension().lastPathComponent
      #expect(configuration.activates == (name != "background"))
      trace.record(name)
      return .init(.testing(.init(name)))
    })) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        runningApplicationsLookup: { id in running.contains(id.value) ? [.init(.testing(id))] : [] },
      )) {
        var snapshot = UserSpace.Snapshot(apps: .init())
        for name in names {
          var command = try waitPathCommand(identifier: name, name: name)
          command.modifiers = [.onlyIfNotRunning]
          if name == "background" { command.modifiers.insert(.background) }
          snapshot = try await executor.execute(command, cgEventType: .keyDown, snapshot: snapshot)
        }
      }
    }
    #expect(await trace.finish() == names.filter { !running.contains($0) })
  }

  @Test(arguments: ["wrongTarget", "timeout", "failed", "cancelled"])
  @MainActor func `background peek press evidence`(_ scenario: String) async throws {
    var command = try waitPathCommand()
    command.action = .peek
    command.modifiers = [.onlyIfNotRunning, .background]
    let trace = WaitPathTrace()
    let executor = Application.Executor(
      .testing,
      wait: Operation.Wait(.testing, retries: 1, sleep: { _ in trace.record("wait") }),
      peekRelease: { _ in Issue.record("Unexpected release"); return .none },
    )
    await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, configuration in
      #expect(!configuration.activates)
      trace.record("launch")
      if scenario == "failed" { throw WaitPathError.reopenFailed }
      if scenario == "cancelled" { throw CancellationError() }
      return .init(.testing(.init(scenario == "wrongTarget" ? "example.other" : "example.target")))
    })) {
      await ApplicationSystem.RunningApplication.Testing.$mock
        .withValue(.init(runningApplicationsLookup: { _ in [] })) {
          do {
            _ = try await executor.execute(command, cgEventType: .keyDown, snapshot: .init(apps: .init()))
            // Legacy completion is not proof that the requested process launched.
            trace.record("returned")
          } catch is CancellationError {
            trace.record("cancelled")
          } catch WaitPathError.reopenFailed {
            trace.record("failed")
          } catch { Issue.record(error) }
        }
    }
    let expected = ["failed", "cancelled"].contains(scenario) ? ["launch", scenario] : ["launch", "wait", "returned"]
    #expect(await trace.finish() == expected)
  }

  @Test(arguments: ["background", "electron"], [false, true])
  @MainActor func `wait path background and electron music`(route: String, music: Bool) async throws {
    let identifier = ApplicationSystem.BundleIdentifier(music ? "com.apple.Music" : "example.target")
    var command = try waitPathCommand(identifier: identifier.value)
    if route == "background" { command.modifiers.insert(.background) }
    if route == "electron" { command.application.metadata.isElectron = true }
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let trace = WaitPathTrace()
    let wait = Operation.Wait(.testing, retries: 2, finalSleepDuration: .milliseconds(37), sleep: { duration in
      #expect(duration == .milliseconds(37))
      trace.record("final sleep")
    })
    let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: {
      trace.record("unexpected owners"); return []
    }, willExecute: { _ in trace.record("hook") })

    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, configuration in
      #expect(configuration.activates == (route == "electron"))
      trace.record("launch")
      return target
    })) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        isFinishedLaunching: { trace.record("finished true"); return true },
        runningApplicationsLookup: { requested in
          #expect(requested == identifier)
          trace.record("lookup")
          return [target]
        },
      )) {
        let initial = UserSpace.Snapshot(apps: .init())
        let result = try await executor.execute(command, cgEventType: nil, snapshot: initial)
        #expect(result !== initial)
      }
    }
    #expect(await trace.finish() == (music ? ["hook", "launch"] : [
      "hook",
      "launch",
      "lookup",
      "finished true",
      "final sleep",
    ]))
  }

  @Test(arguments: ["unavailable", "finished", "missing", "running-guard", "self", "peek-no-event"])
  @MainActor func `wait path ordinary early returns and unavailable app`(route: String) async throws {
    var command = try waitPathCommand()
    if route == "running-guard" { command.modifiers.insert(.onlyIfNotRunning) }
    if route == "peek-no-event" { command.action = .peek }
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let initial = UserSpace.Snapshot(apps: .init())
    let trace = WaitPathTrace()
    let wait = Operation.Wait(.testing, retries: 2, pollingInterval: .milliseconds(11), sleep: { duration in
      #expect(duration == .milliseconds(11))
      trace.record("poll sleep")
    })
    let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: {
      trace.record("owners"); return route == "missing" ? [] : ["Target"]
    }, willExecute: { _ in trace.record("hook") }, selfApplication: route == "self" ? .init(
      bundleIdentifier: identifier,
      open: {
        trace.record("self")
      },
    ) : nil)
    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
      trace.record("launch"); return target
    })) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        isFinishedLaunching: { trace.record("finished \(route == "finished")"); return route == "finished" },
        runningApplicationsLookup: { requested in
          #expect(requested == identifier)
          trace.record("lookup")
          return route == "missing" || route == "unavailable" ? [] : [target]
        },
      )) {
        let result = try await executor.execute(command, cgEventType: nil, snapshot: initial)
        #expect((result === initial) == (["running-guard", "self", "peek-no-event"].contains(route)))
      }
    }
    let expected: [String] = switch route {
    case "running-guard": ["hook", "lookup"]
    case "self": ["hook", "self"]
    case "peek-no-event": ["hook"]
    case "missing": ["hook", "owners", "launch", "lookup"]
    case "finished": ["hook", "owners", "launch", "lookup", "finished true"]
    default: ["hook", "owners", "launch", "lookup", "lookup", "poll sleep", "lookup", "poll sleep"]
    }
    let actual = await trace.finish()
    #expect(actual == expected)
  }

  private func checkReopen(_ trace: WaitPathTrace, route: String) async {
    var expected = ["hook", "owners", "lookup", "activate"]
    if route == "reopen" || route == "failed-reopen" { expected.append("reopen") }
    if route != "reopen" { expected.append("fallback") }
    expected += [
      "lookup",
      "finished false",
      "lookup",
      "finished false",
      "poll sleep",
      "lookup",
      "finished false",
      "poll sleep",
    ]
    #expect(await trace.finish() == expected)
  }
#endif
