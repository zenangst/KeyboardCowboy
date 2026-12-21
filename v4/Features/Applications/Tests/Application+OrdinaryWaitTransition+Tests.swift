#if DEBUG
  @testable import AppleScriptRuntime
  @testable import ApplicationsFeature
  @testable import ApplicationSystem
  import Commands
  import Foundation
  import Testing
  import UserSpace

  private struct OrdinaryWaitTrace: Sendable {
    let stream: AsyncStream<String>
    let continuation: AsyncStream<String>.Continuation

    init() {
      (stream, continuation) = AsyncStream.makeStream()
    }

    func record(_ event: String) { continuation.yield(event) }

    func finish() async -> [String] {
      continuation.finish()
      var events: [String] = []
      for await event in stream { events.append(event) }
      return events
    }
  }

  private enum OrdinaryOpenFailure: Error { case launch }

  private func ordinaryWaitCommand() throws -> Command.Application {
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","modifiers":["waitForAppToLaunch"],"meta":{"id":"wait-transition","name":"Open","enabled":true}}
    """#
    return try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  }

  @Test(arguments: ["reopen", "fallback", "post-launch-rejected"])
  @MainActor func `ordinary open waits until launching finishes`(route: String) async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let frontmost = route == "post-launch-rejected"
      ? ApplicationSystem.RunningApplication(.testing(.init("example.other"))) : target
    let trace = OrdinaryWaitTrace()

    // The synchronous finished-launching callback cannot await an actor. A bounded
    // stream supplies two unfinished reads before subsequent reads report finished.
    let (unfinishedReads, readContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(2))
    let wait = ordinaryWait(trace)
    let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: {
      trace.record("owners")
      return route == "fallback" ? [] : ["Target"]
    })

    try await Application.Workspace.Testing.$mock.withValue(.init(
      frontmostApplication: frontmost,
      openApplication: { url, _ in
        #expect(url.path() == "/Applications/Target.app")
        trace.record(route == "post-launch-rejected" ? "launch" : "reopen")
        return target
      },
    )) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { from, options in
          #expect(from === frontmost)
          #expect(options == (route == "post-launch-rejected" ? [] : [.activateAllWindows]))
          trace.record("activate")
          return route != "post-launch-rejected"
        },
        isFinishedLaunching: {
          finishedLaunching(readContinuation, trace: trace)
        },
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
          let initial = UserSpace.Snapshot(apps: .init())
          let result = try await executor.execute(ordinaryWaitCommand(), cgEventType: nil, snapshot: initial)
          #expect(result !== initial)
          #expect(result.apps.frontMost?.runningApplication === frontmost)
        }
      }
    }
    readContinuation.finish()
    await checkWait(unfinishedReads, route: route, trace: trace)
  }

  @Test(arguments: ["launch", "reopen-fallback", "missing-fallback"])
  @MainActor func `ordinary open failures prevent tail wait`(route: String) async {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let frontmost = route == "launch" ? ApplicationSystem.RunningApplication(.testing(.init("example.other"))) : target
    let trace = OrdinaryWaitTrace()
    let wait = Operation.Wait(.testing, sleep: { _ in trace.record("unexpected wait") })
    let executor = Application.Executor(.testing, wait: wait, windowOwnerNames: {
      trace.record("owners")
      return ["Target"]
    })

    await Application.Workspace.Testing.$mock.withValue(.init(
      frontmostApplication: frontmost,
      openApplication: { _, _ in
        trace.record(route == "launch" ? "launch" : "reopen")
        throw OrdinaryOpenFailure.launch
      },
    )) {
      await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { _, _ in trace.record("activate"); return true },
        isFinishedLaunching: { trace.record("unexpected finished check"); return false },
        runningApplicationsLookup: { requested in
          #expect(requested == identifier)
          trace.record("lookup")
          return route == "missing-fallback" ? [] : [target]
        },
      )) {
        await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
          trace.record("fallback")
          return NSError(domain: "ordinary-open-test", code: 73)
        })) {
          do {
            _ = try await executor.execute(ordinaryWaitCommand(), cgEventType: nil, snapshot: .init(apps: .init()))
            Issue.record("Expected ordinary open to fail")
          } catch OrdinaryOpenFailure.launch {
            #expect(route == "launch")
          } catch let AppleScriptRuntime.NSAppleScript.Error.unableToExecute(error) {
            #expect(route != "launch")
            #expect((error as NSError).domain == "com.zenangst.KeyboardCowboy.AppleScriptPlugin")
            #expect((error as NSError).code == 73)
          } catch {
            Issue.record("Unexpected error: \(error)")
          }
        }
      }
    }
    let expected: [String] = switch route {
    case "launch": ["owners", "launch"]
    case "reopen-fallback": ["owners", "lookup", "activate", "reopen", "fallback"]
    default: ["owners", "lookup", "fallback"]
    }
    #expect(await trace.finish() == expected)
  }

  private func ordinaryWait(_ trace: OrdinaryWaitTrace) -> ApplicationsFeature.Operation.Wait {
    Operation.Wait(
      .testing,
      retries: 3,
      finalSleepDuration: .milliseconds(37),
      pollingInterval: .milliseconds(11),
      sleep: { duration in
        if duration == .milliseconds(11) {
          trace.record("poll sleep")
        } else if duration == .milliseconds(37) {
          trace.record("settle sleep")
        } else { trace.record("unexpected sleep \(duration)") }
      },
    )
  }

  private func finishedLaunching(_ readContinuation: AsyncStream<Void>.Continuation, trace: OrdinaryWaitTrace) -> Bool {
    switch readContinuation.yield(()) {
    case .enqueued:
      trace.record("unfinished")
      return false
    case .dropped:
      trace.record("finished")
      return true
    case .terminated:
      trace.record("unexpected terminated script")
      return false
    @unknown default:
      trace.record("unexpected script result")
      return false
    }
  }

  private func checkWait(_ unfinishedReads: AsyncStream<Void>, route: String, trace: OrdinaryWaitTrace) async {
    var readCount = 0
    for await _ in unfinishedReads { readCount += 1 }
    #expect(readCount == 2)

    let opening: [String] = switch route {
    case "reopen": ["owners", "lookup", "activate", "reopen"]
    case "fallback": ["owners", "lookup", "activate", "fallback"]
    default: ["owners", "launch", "lookup", "activate"]
    }
    #expect(await trace.finish() == opening + [
      "lookup", "unfinished", // Tail-wait eligibility check.
      "lookup", "unfinished", "poll sleep", "lookup", "finished", "settle sleep",
    ])
  }
#endif
