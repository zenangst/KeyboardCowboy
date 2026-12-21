#if DEBUG
  @testable import AppleScriptRuntime
  @testable import ApplicationsFeature
  @testable import ApplicationSystem
  import Commands
  import Foundation
  import System
  import Testing
  import UserSpace

  private enum ExecutorLaunchError: Error {
    case failed
  }

  private enum TestWaitError: Error {
    case reached
  }

  private actor OpenTrace {
    private(set) var events: [String] = []
    func record(_ event: String) { events.append(event) }
  }

  @Test(arguments: ["open", "close", "hide", "unhide", "peek"])
  @MainActor func `self application runs after hook for every action`(action: String) async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.host")
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.host","bundleName":"Host","path":"/Applications/Host.app"},\#
    "action":"\#(action)","meta":{"id":"saved-command","name":"Host","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let (events, continuation) = AsyncStream<String>.makeStream()
    let executor = Application.Executor(.testing, willExecute: { _ in
      continuation.yield("hook")
    }, selfApplication: .init(bundleIdentifier: identifier, open: {
      continuation.yield("self")
    }))

    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
      Issue.record("Self-app handling must intercept the command")
      return .init(.testing(nil))
    })) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        runningApplicationsLookup: { _ in Issue.record("Self-app handling must intercept the command"); return [] },
      )) {
        let result = try await executor.execute(command, cgEventType: .keyDown, snapshot: snapshot)
        #expect(result === snapshot)
      }
    }
    continuation.finish()
    var recorded: [String] = []
    for await event in events { recorded.append(event) }
    #expect(recorded == ["hook", "self"])
  }

  @Test @MainActor func `only if not running guard precedes self application handler`() async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.host")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.host","bundleName":"Host","path":"/Applications/Host.app"},\#
    "action":"close","modifiers":["onlyIfNotRunning"],"meta":{"id":"saved-command","name":"Host","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let (events, continuation) = AsyncStream<String>.makeStream()
    let executor = Application.Executor(.testing, willExecute: { _ in
      continuation.yield("hook")
    }, selfApplication: .init(bundleIdentifier: identifier, open: {
      Issue.record("Running-app guard must precede self-app handler")
    }))

    try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
      runningApplicationsLookup: { _ in continuation.yield("lookup"); return [target] },
    )) {
      let result = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
      #expect(result === snapshot)
    }
    continuation.finish()
    var recorded: [String] = []
    for await event in events { recorded.append(event) }
    #expect(recorded == ["hook", "lookup"])
  }

  @Test @MainActor func `will execute precedes only if not running guard`() async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","modifiers":["onlyIfNotRunning"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let (events, continuation) = AsyncStream<String>.makeStream()
    let executor = Application.Executor(.testing, willExecute: { received in
      #expect(received.meta.id == "saved-command")
      continuation.yield("hook")
    })

    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
      Issue.record("A running target must not be launched")
      return target
    })) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        runningApplicationsLookup: { requested in
          #expect(requested == identifier)
          continuation.yield("lookup")
          return [target]
        },
      )) {
        let result = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
        #expect(result === snapshot)
      }
    }
    continuation.finish()
    var recorded: [String] = []
    for await event in events { recorded.append(event) }
    #expect(recorded == ["hook", "lookup"])
  }

  @Test @MainActor func `cancellation during will execute prevents lookup`() async throws {
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","modifiers":["onlyIfNotRunning"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let cancelled = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
      group.addTask {
        await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
          runningApplicationsLookup: { _ in Issue.record("Cancelled hook must prevent lookup"); return [] },
        )) {
          do {
            _ = try await Application.Executor(.testing, willExecute: { _ in
              withUnsafeCurrentTask { $0?.cancel() }
            })
            .execute(command, cgEventType: nil, snapshot: snapshot)
            return false
          } catch is CancellationError {
            return true
          } catch {
            return false
          }
        }
      }
      return await group.next() ?? false
    }
    #expect(cancelled)
  }

  @Test @MainActor func `cancellation during running guard is not swallowed`() async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","modifiers":["onlyIfNotRunning"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let cancelled = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
      group.addTask {
        await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
          runningApplicationsLookup: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return [target]
          },
        )) {
          do {
            _ = try await Application.Executor(.testing).execute(command, cgEventType: nil, snapshot: snapshot)
            return false
          } catch is CancellationError {
            return true
          } catch {
            return false
          }
        }
      }
      return await group.next() ?? false
    }
    #expect(cancelled)
  }

  @Test @MainActor func `frontmost app with tracked window reopens`() async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let trace = OpenTrace()
    let executor = Application.Executor(.testing, windowOwnerNames: {
      await trace.record("owners")
      return ["Target"]
    })

    try await Application.Workspace.Testing.$mock.withValue(.init(
      frontmostApplication: target,
      openApplication: { url, _ in
        #expect(url.path() == "/Applications/Target.app")
        await trace.record("reopen")
        return target
      },
    )) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { _, _ in true }, runningApplications: [target],
      )) {
        try await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
          Issue.record("Unexpected fallback for successful reopen")
          return nil
        })) {
          _ = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
        }
      }
    }
    #expect(await trace.events == ["owners", "reopen"])
  }

  @Test(arguments: [
    false,
    true,
  ]) @MainActor func `frontmost no window or failed reopen uses fallback`(hasWindow: Bool) async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let trace = OpenTrace()
    let executor = Application.Executor(.testing, windowOwnerNames: {
      await trace.record("owners")
      return hasWindow ? ["Target"] : ["Other"]
    })

    await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: target, openApplication: { _, _ in
      await trace.record("reopen")
      throw ExecutorLaunchError.failed
    })) {
      await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { _, _ in true }, runningApplications: [target],
      )) {
        await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
          NSError(domain: "test", code: 77)
        })) {
          do {
            _ = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
            Issue.record("Expected fallback failure")
          } catch let AppleScriptRuntime.NSAppleScript.Error.unableToExecute(error) {
            #expect((error as NSError).code == 77)
          } catch {
            Issue.record("Unexpected error: \(error)")
          }
        }
      }
    }
    #expect(await trace.events == (hasWindow ? ["owners", "reopen"] : ["owners"]))
  }

  @Test @MainActor func `cancelled reopen does not run fallback`() async throws {
    let target = ApplicationSystem.RunningApplication(.testing(.init("example.target")))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let executor = Application.Executor(.testing, windowOwnerNames: { ["Target"] })

    await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: target, openApplication: { _, _ in
      throw CancellationError()
    })) {
      await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { _, _ in true }, runningApplications: [target],
      )) {
        await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
          Issue.record("Cancelled reopen must not trigger fallback")
          return nil
        })) {
          await #expect(throws: CancellationError.self) {
            try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
          }
        }
      }
    }
  }

  @Test(arguments: [(true, true), (false, true), (false, false)])
  @MainActor func `non frontmost launch activates according to window state`(
    hasWindow: Bool,
    hasFrontmost: Bool,
  ) async throws {
    let target = ApplicationSystem.RunningApplication(.testing(.init("example.target")))
    let frontmost = ApplicationSystem.RunningApplication(.testing(.init("example.other")))
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let trace = OpenTrace()
    let executor = Application.Executor(.testing, windowOwnerNames: {
      await trace.record("owners")
      return hasWindow ? ["Target"] : ["Other"]
    })

    try await confirmation("Expected one activation") { confirmed in
      try await Application.Workspace.Testing.$mock.withValue(.init(
        frontmostApplication: hasFrontmost ? frontmost : nil,
        openApplication: { _, _ in await trace.record("launch"); return target },
      )) {
        try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
          activate: { options in
            #expect(!hasFrontmost)
            #expect(options == [.activateAllWindows])
            confirmed()
            return false
          },
          activateFrom: { from, options in
            #expect(from === frontmost)
            #expect(options == (hasWindow ? [] : [.activateAllWindows]))
            confirmed()
            return false
          },
          runningApplications: [target],
        )) {
          _ = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
        }
      }
    }
    #expect(await trace.events == ["owners", "launch"])
  }

  @Test @MainActor func `non frontmost missing target skips wait`() async throws {
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let snapshot = UserSpace.Snapshot(apps: .init())
    let trace = OpenTrace()
    let wait = Operation.Wait(.testing, sleep: { _ in Issue.record("Missing target should skip tail wait") })
    let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: { [] })

    try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
      await trace.record("launch")
      return .init(.testing(nil))
    })) {
      _ = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
    }
    #expect(await trace.events == ["launch"])
  }

#endif
