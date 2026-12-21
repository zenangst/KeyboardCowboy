#if DEBUG
  @testable import AppleScriptRuntime
  @testable import ApplicationsFeature
  @testable import ApplicationSystem
  import Commands
  import Foundation
  import System
  import Testing
  import UserSpace

  private enum ExecutorLaunchError: Error { case failed }
  private actor LaunchEvents { private(set) var count = 0; func record() { count += 1 } }

  @Test @MainActor func `cancellation before effects prevents hide and unhide`() async throws {
    let frontmostID = ApplicationSystem.BundleIdentifier("example.frontmost")
    let targetID = ApplicationSystem.BundleIdentifier("example.target")
    let frontmost = ApplicationSystem.RunningApplication(.testing(frontmostID))
    let target = ApplicationSystem.RunningApplication(.testing(targetID))
    let snapshot = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: frontmostID, runningApplication: frontmost),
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

  @Test @MainActor func `cancelled executor does not look up or terminate`() async throws {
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

  @Test @MainActor func `cancellation after launch prevents wait lookup`() async throws {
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

  @Test @MainActor func `executor propagates termination failure`() async throws {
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

  @Test @MainActor func `executor propagates launch failure`() async throws {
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

  @Test @MainActor func `executor returns refreshed snapshot for consecutive commands`() async throws {
    let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
    let second = ApplicationSystem.RunningApplication(.testing(.init("example.second")))
    let initial = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: .init("example.first"), runningApplication: first),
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

  @Test @MainActor func `executor refreshes open but not peek`() async throws {
    let first = ApplicationSystem.RunningApplication(.testing(.init("example.first")))
    let second = ApplicationSystem.RunningApplication(.testing(.init("example.second")))
    let initial = UserSpace.Snapshot(apps: .init(
      frontMost: .init(bundleIdentifier: .init("example.first"), runningApplication: first),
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

  @Test @MainActor func `executor falls back after frontmost activation rejection`() async throws {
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

  @Test @MainActor func `executor propagates bring to front failure`() async throws {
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
          } catch let AppleScriptRuntime.NSAppleScript.Error.unableToExecute(error) {
            #expect((error as NSError).code == 42)
          } catch {
            Issue.record("Unexpected error: \(error)")
          }
        }
      }
    }
  }

  @Test @MainActor func `cancelled activation is not reported as failure`() async throws {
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
