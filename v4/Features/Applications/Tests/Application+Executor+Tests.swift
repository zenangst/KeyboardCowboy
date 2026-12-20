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
@MainActor func selfApplicationRunsAfterHookForEveryAction(action: String) async throws {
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

@Test @MainActor func onlyIfNotRunningGuardPrecedesSelfApplicationHandler() async throws {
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

@Test @MainActor func willExecutePrecedesOnlyIfNotRunningGuard() async throws {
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

@Test @MainActor func cancellationDuringWillExecutePreventsLookup() async throws {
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

@Test @MainActor func cancellationDuringRunningGuardIsNotSwallowed() async throws {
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

@Test @MainActor func frontmostAppWithTrackedWindowReopens() async throws {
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
    }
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
  true
]) @MainActor func frontmostNoWindowOrFailedReopenUsesFallback(hasWindow: Bool) async throws {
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
        } catch AppleScriptRuntime.NSAppleScript.Error.unableToExecute(let error) {
          #expect((error as NSError).code == 77)
        } catch {
          Issue.record("Unexpected error: \(error)")
        }
      }
    }
  }
  #expect(await trace.events == (hasWindow ? ["owners", "reopen"] : ["owners"]))
}

@Test @MainActor func cancelledReopenDoesNotRunFallback() async throws {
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
@MainActor func nonFrontmostLaunchActivatesAccordingToWindowState(hasWindow: Bool, hasFrontmost: Bool) async throws {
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

@Test @MainActor func nonFrontmostMissingTargetSkipsWait() async throws {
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

@Test(arguments: [
  false,
  true
]) @MainActor func backgroundAndElectronBypassWindowOrchestration(electron: Bool) async throws {
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  var command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  if electron {
    command.application.metadata.isElectron = true
  } else {
    command.modifiers.insert(.background)
  }
  let snapshot = UserSpace.Snapshot(apps: .init())
  let trace = OpenTrace()
  let wait = Operation.Wait(.testing, retries: 0)
  let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: {
    Issue.record("Background and Electron routes must skip window lookup")
    return []
  })

  try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, configuration in
    #expect(configuration.activates == electron)
    await trace.record("launch")
    return .init(.testing(nil))
  })) {
    _ = try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
  }
  #expect(await trace.events == ["launch"])
}

@Test @MainActor func waitModifierPollsAfterOrdinaryLaunch() async throws {
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let trace = OpenTrace()
  let executor = Application.Executor(.testing, sleep: { _ in
    await trace.record("wait")
    throw TestWaitError.reached
  })

  await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
    await trace.record("launch")
    return ApplicationSystem.RunningApplication(.testing(nil))
  })) {
    await #expect(throws: TestWaitError.reached) {
      try await executor.execute(command, cgEventType: nil, snapshot: snapshot)
    }
  }
  #expect(await trace.events == ["launch", "wait"])
}

@Test @MainActor func waitModifierSkipsAlreadyFinishedApplication() async throws {
  let identifier = ApplicationSystem.BundleIdentifier("example.target")
  let target = ApplicationSystem.RunningApplication(.testing(identifier))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let trace = OpenTrace()
  let wait = Operation.Wait(.testing, sleep: { _ in Issue.record("A finished app must not be polled") })

  try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
    await trace.record("launch")
    return target
  })) {
    try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
      isFinishedLaunching: { true }, runningApplications: [target],
    )) {
      _ = try await Application.Executor(.testing, wait: wait).execute(command, cgEventType: nil, snapshot: snapshot)
    }
  }
  #expect(await trace.events == ["launch"])
}

@Test(arguments: [
  true,
  false
]) @MainActor func waitModifierFollowsActivationAndFallback(activationSucceeds: Bool) async throws {
  let identifier = ApplicationSystem.BundleIdentifier("example.target")
  let target = ApplicationSystem.RunningApplication(.testing(identifier))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let (events, continuation) = AsyncStream<String>.makeStream()
  let wait = Operation.Wait(.testing, sleep: { _ in
    continuation.yield("wait")
    throw TestWaitError.reached
  })

  await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: target)) {
    await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
      activateFrom: { _, _ in
        continuation.yield("activate")
        return activationSucceeds
      },
      isFinishedLaunching: { false },
      runningApplications: [target],
    )) {
      await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
        continuation.yield("fallback")
        return nil
      })) {
        await #expect(throws: TestWaitError.reached) {
          try await Application.Executor(.testing, wait: wait).execute(command, cgEventType: nil, snapshot: snapshot)
        }
      }
    }
  }
  continuation.finish()
  var recorded: [String] = []
  for await event in events { recorded.append(event) }
  #expect(recorded == (activationSucceeds ? ["activate", "wait"] : ["activate", "fallback", "wait"]))
}

@Test(arguments: [
  false,
  true
]) @MainActor func waitTimeoutContinuesWithoutRepeatingWait(background: Bool) async throws {
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  var command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  if background { command.modifiers.insert(.background) }
  let snapshot = UserSpace.Snapshot(apps: .init())
  let trace = OpenTrace()
  let wait = Operation.Wait(.testing, retries: 1, sleep: { _ in await trace.record("wait") })

  try await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
    await trace.record("launch")
    return .init(.testing(nil))
  })) {
    _ = try await Application.Executor(.testing, wait: wait).execute(command, cgEventType: nil, snapshot: snapshot)
  }
  #expect(await trace.events == ["launch", "wait"])
}

private actor LaunchEvents {
  private(set) var count = 0
  func record() { count += 1 }
}

@Test @MainActor func cancellationBeforeEffectsPreventsHideAndUnhide() async throws {
  let frontmostID = ApplicationSystem.BundleIdentifier("example.frontmost")
  let targetID = ApplicationSystem.BundleIdentifier("example.target")
  let frontmost = ApplicationSystem.RunningApplication(.testing(frontmostID))
  let target = ApplicationSystem.RunningApplication(.testing(targetID))
  let snapshot = UserSpace.Snapshot(apps: .init(
    frontMost: .init(bundleIdentifier: frontmostID, runningApplication: frontmost)
  ))

  for action in ["hide", "unhide"] {
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"\#(action)","meta":{"id":"saved-command","name":"Target","enabled":true}}
    """#
    let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
    let cancelled = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
      group.addTask {
        await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: frontmost)) {
          await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
            activate: { _ in withUnsafeCurrentTask { $0?.cancel() }; return true },
            runningApplicationsLookup: { _ in
              if action == "unhide" { withUnsafeCurrentTask { $0?.cancel() } }
              return [target]
            },
            onHide: { _ in Issue.record("Hide ran after cancellation"); return true },
            onUnhide: { _ in Issue.record("Unhide ran after cancellation"); return true },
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
      }
      return await group.next() ?? false
    }
    #expect(cancelled, "Expected cancellation for \(action)")
  }
}

@Test @MainActor func cancelledExecutorDoesNotLookUpOrTerminate() async throws {
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"close","meta":{"id":"saved-command","name":"Close","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let cancelled = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
    group.addTask {
      withUnsafeCurrentTask { $0?.cancel() }
      return await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        runningApplicationsLookup: { _ in
          Issue.record("A cancelled command must not look up an application")
          return []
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

@Test @MainActor func cancellationAfterLaunchPreventsWaitLookup() async throws {
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","modifiers":["background"],"meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let events = LaunchEvents()
  let cancelled = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
    group.addTask {
      await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        runningApplicationsLookup: { _ in
          Issue.record("A cancelled launch must not start polling")
          return []
        },
      )) {
        await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
          await events.record()
          withUnsafeCurrentTask { $0?.cancel() }
          return ApplicationSystem.RunningApplication(.testing(nil))
        })) {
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
    }
    return await group.next() ?? false
  }
  #expect(cancelled)
  #expect(await events.count == 1)
}

@Test @MainActor func executorPropagatesTerminationFailure() async throws {
  let identifier = ApplicationSystem.BundleIdentifier("example.target")
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"close","meta":{"id":"saved-command","name":"Close","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())

  await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
    runningApplications: [ApplicationSystem.RunningApplication(.testing(identifier))],
    terminate: false,
  )) {
    await #expect(throws: Application.Executor.ExecutionError.failedToTerminate(identifier)) {
      try await Application.Executor(.testing).execute(command, cgEventType: nil, snapshot: snapshot)
    }
  }
  #expect(snapshot.apps.frontMost == nil)
}

@Test @MainActor func executorPropagatesLaunchFailure() async throws {
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let initial = UserSpace.Snapshot(apps: .init())
  let executor = Application.Executor(.testing)

  await Application.Workspace.Testing.$mock.withValue(.init(openApplication: { _, _ in
    await Task.yield()
    throw ExecutorLaunchError.failed
  })) {
    await #expect(throws: ExecutorLaunchError.failed) {
      try await executor.execute(command, cgEventType: nil, snapshot: initial)
    }
  }
  #expect(initial.apps.frontMost == nil)
  #expect(initial.apps.previous == nil)
}

@Test @MainActor func executorReturnsRefreshedSnapshotForConsecutiveCommands() async throws {
  let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
  let second = ApplicationSystem.RunningApplication(.testing(.init("example.second")))
  let initial = UserSpace.Snapshot(apps: .init(
    frontMost: .init(bundleIdentifier: .init("example.first"), runningApplication: first)
  ))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"close","meta":{"id":"saved-command","name":"Close","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let executor = Application.Executor(.testing)

  try await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: second)) {
    let updated = try await executor.execute(command, cgEventType: nil, snapshot: initial)
    #expect(updated.apps.frontMost?.runningApplication === second)
    #expect(updated.apps.previous?.runningApplication === first)
    let next = try await executor.execute(command, cgEventType: nil, snapshot: updated)
    #expect(next.apps.frontMost?.runningApplication === second)
    #expect(next.apps.previous?.runningApplication === first)
    #expect(initial.apps.frontMost?.runningApplication === first)
  }
}

@Test @MainActor func executorRefreshesOpenButNotPeek() async throws {
  let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
  let second = ApplicationSystem.RunningApplication(.testing(.init("example.second")))
  let initial = UserSpace.Snapshot(apps: .init(
    frontMost: .init(bundleIdentifier: .init("example.first"), runningApplication: first)
  ))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.second","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  var command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let executor = Application.Executor(.testing)

  try await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: second)) {
    try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
      activateFrom: { _, _ in true }, runningApplications: [second],
    )) {
      let updated = try await executor.execute(command, cgEventType: nil, snapshot: initial)
      #expect(updated.apps.frontMost?.runningApplication === second)
      #expect(updated.apps.previous?.runningApplication === first)
      command.action = .peek
      let untouched = try await executor.execute(command, cgEventType: nil, snapshot: initial)
      #expect(untouched === initial)
    }
  }
}

@Test @MainActor func executorFallsBackAfterFrontmostActivationRejection() async throws {
  let identifier = ApplicationSystem.BundleIdentifier("example.target")
  let target = ApplicationSystem.RunningApplication(.testing(identifier))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let (events, continuation) = AsyncStream<String>.makeStream()

  try await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: target)) {
    try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
      activateFrom: { _, _ in continuation.yield("activate"); return false }, runningApplications: [target],
    )) {
      try await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
        continuation.yield("fallback")
        return nil
      })) {
        _ = try await Application.Executor(.testing).execute(command, cgEventType: nil, snapshot: snapshot)
      }
    }
  }
  continuation.finish()
  var recorded: [String] = []
  for await event in events { recorded.append(event) }
  #expect(recorded == ["activate", "fallback"])
}

@Test @MainActor func executorPropagatesBringToFrontFailure() async throws {
  let identifier = ApplicationSystem.BundleIdentifier("example.target")
  let target = ApplicationSystem.RunningApplication(.testing(identifier))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())

  await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: target)) {
    await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
      activateFrom: { _, _ in false }, runningApplications: [target],
    )) {
      await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
        NSError(domain: "test", code: 42)
      })) {
        do {
          _ = try await Application.Executor(.testing).execute(command, cgEventType: nil, snapshot: snapshot)
          Issue.record("Expected AppleScript failure")
        } catch AppleScriptRuntime.NSAppleScript.Error.unableToExecute(let error) {
          #expect((error as NSError).code == 42)
        } catch {
          Issue.record("Unexpected error: \(error)")
        }
      }
    }
  }
}

@Test @MainActor func cancelledActivationIsNotReportedAsFailure() async throws {
  let target = ApplicationSystem.RunningApplication(.testing(.init("example.target")))
  let fixture = #"""
  {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
  "action":"open","meta":{"id":"saved-command","name":"Open","enabled":true}}
  """#
  let command = try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  let snapshot = UserSpace.Snapshot(apps: .init())
  let cancelled = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
    group.addTask {
      await Application.Workspace.Testing.$mock.withValue(.init(frontmostApplication: target)) {
        await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
          activateFrom: { _, _ in withUnsafeCurrentTask { $0?.cancel() }; return false },
          runningApplications: [target],
        )) {
          await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
            Issue.record("Cancellation must not trigger activation fallback")
            return nil
          })) {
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
      }
    }
    return await group.next() ?? false
  }
  #expect(cancelled)
}
#endif
