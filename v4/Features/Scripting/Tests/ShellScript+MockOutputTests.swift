import Foundation
@testable import ProcessSystem
@testable import ScriptingFeature
import Testing

#if DEBUG
  private enum MockReadError: Error { case failed }

  @Test func `nonzero exit preserves both streams and stops the next command`() throws {
    let process = ShellScript.Builder(.testing).buildExecutable(at: URL(fileURLWithPath: "/fixture"), arguments: [])
    let stdout = Data("output".utf8), stderr = Data("diagnostic".utf8)
    let calls = TestResults()
    let mock = ProcessSystem.Process.Mock(run: {
      #expect(!calls.didRun)
      calls.didRun = true
    }, waitUntilExit: {}, terminationStatus: 23, readStandardOutput: { stdout }, readStandardError: { stderr })
    do {
      _ = try ProcessSystem.Process.Testing.$mock.withValue(mock) {
        try ShellScript.Executor(.testing).execute([process, process])
      }
      Issue.record("Expected a nonzero exit")
    } catch let error as ScriptProcessError {
      #expect(error.status == 23 && error.stdout == stdout && error.stderr == stderr)
    }
    #expect(calls.didRun)
  }

  @Test(arguments: ["empty", "invalid", "nil", "failure"])
  func `scripted process streams are independent`(route: String) async throws {
    let (events, continuation) = AsyncStream<String>.makeStream()
    let process = ShellScript.Builder(.testing).buildExecutable(
      at: URL(fileURLWithPath: "/bin/echo"), arguments: [],
    )
    let mock = ProcessSystem.Process.Mock(
      run: { continuation.yield("run") },
      waitUntilExit: { continuation.yield("wait") },
      readStandardOutput: {
        continuation.yield("stdout")
        switch route {
        case "empty": return Data()
        case "invalid": return Data([0xFF])
        case "nil": return nil
        default: throw MockReadError.failed
        }
      },
      readStandardError: { continuation.yield("stderr"); return Data("diagnostic".utf8) },
    )

    try ProcessSystem.Process.Testing.$mock.withValue(mock) {
      if route == "failure" {
        #expect(throws: MockReadError.failed) { try ShellScript.Executor(.testing).execute(process) }
      } else {
        let output = try ShellScript.Executor(.testing).execute(process)
        #expect(output == (route == "empty" ? "" : "diagnostic"))
      }
    }
    continuation.finish()
    var observed: [String] = []
    for await event in events { observed.append(event) }
    #expect(observed == (route == "failure" ? ["run", "stdout"] : ["run", "stdout", "stderr", "wait"]))
  }
#endif
