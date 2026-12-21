#if DEBUG
  @testable import AppleScriptRuntime
  @testable import ApplicationsFeature
  @testable import ApplicationSystem
  import Commands
  import Foundation
  import Testing
  import UserSpace

  @Test(arguments: ["unavailable", "matching", "other", "missing", "no-frontmost"])
  @MainActor func `non frontmost ordinary open orders launch lookup and best effort activation`(
    route: String,
  ) async throws {
    let identifier = ApplicationSystem.BundleIdentifier("example.target")
    let frontmost = ApplicationSystem.RunningApplication(.testing(.init("example.frontmost")))
    let launched = ApplicationSystem.RunningApplication(.testing(.init("example.launched")))
    let target = ApplicationSystem.RunningApplication(.testing(identifier))
    let command = try traceCommand()
    let initial = UserSpace.Snapshot(apps: .init())
    let (events, continuation) = AsyncStream<String>.makeStream()
    let executor = traceExecutor(route, continuation: continuation)

    try await Application.Workspace.Testing.$mock.withValue(.init(
      frontmostApplication: route == "no-frontmost" ? nil : frontmost,
      openApplication: { url, configuration in
        #expect(url.path() == "/Applications/Target.app")
        #expect(configuration.activates)
        continuation.yield("launch")
        return launched
      },
    )) {
      try await ApplicationSystem.RunningApplication.Testing.$mock.withValue(.init(
        activateFrom: { from, options in
          #expect(from === frontmost)
          #expect(options == (route == "matching" ? [] : [.activateAllWindows]))
          continuation.yield("activate-from")
          return false
        },
        runningApplicationsLookup: { requested in
          #expect(requested == identifier)
          continuation.yield("lookup")
          return route == "missing" ? [] : [target]
        },
        onActivate: { application, options in
          #expect(application === target)
          #expect(options == [.activateAllWindows])
          continuation.yield("activate")
          return false
        },
      )) {
        try await AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(execute: {
          Issue.record("Non-frontmost activation rejection must not invoke fallback")
          return nil
        })) {
          let result = try await executor.execute(command, cgEventType: nil, snapshot: initial)
          #expect(result !== initial)
          #expect(result.apps.frontMost?.runningApplication === (route == "no-frontmost" ? nil : frontmost))
        }
      }
    }
    continuation.finish()
    await checkTrace(events, route: route)
  }

  private func traceCommand() throws -> Command.Application {
    let fixture = #"""
    {"application":{"bundleIdentifier":"example.target","bundleName":"Target","path":"/Applications/Target.app"},\#
    "action":"open","meta":{"id":"trace","name":"Open","enabled":true}}
    """#
    return try JSONDecoder().decode(Command.Application.self, from: Data(fixture.utf8))
  }

  private func checkTrace(_ events: AsyncStream<String>, route: String) async {
    var recorded: [String] = []
    for await event in events { recorded.append(event) }
    let expected: [String] = switch route {
    case "unavailable": ["launch"]
    case "missing": ["owners", "launch", "lookup"]
    case "no-frontmost": ["owners", "launch", "lookup", "activate"]
    default: ["owners", "launch", "lookup", "activate-from"]
    }
    #expect(recorded == expected)
  }

  @MainActor private func traceExecutor(
    _ route: String, continuation: AsyncStream<String>.Continuation,
  ) -> Application.Executor {
    let availableOwners: @Sendable () async -> [String] = {
      continuation.yield("owners")
      return route == "matching" ? ["Target"] : ["Other"]
    }
    return Application.Executor(.testing, windowOwnerNames: route == "unavailable" ? nil : availableOwners)
  }
#endif
