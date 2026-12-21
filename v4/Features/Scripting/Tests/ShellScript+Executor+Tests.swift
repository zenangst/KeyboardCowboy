import Darwin
@testable import FileSystem
import Foundation
@testable import ProcessSystem
@testable import ScriptingFeature
import Testing

#if DEBUG
  final class TestResults: @unchecked Sendable {
    var didRun: Bool = false
    var didWaitUntilExit: Bool = false
    var didCreateDirectory: Bool = false
    var didRemoveDirectory: Bool = false
  }

  enum ExecutorTestError: Error {
    case launch, cleanup
  }

  @Test func `executation headless`() throws {
    let builder = ShellScript.Builder(.testing)
    let script = [builder.buildExecutable(at: URL(filePath: "/bin/ls"), arguments: ["-la"])]
    let executor = ShellScript.Executor(.testing)
    let results = TestResults()

    try FileSystem.FileManager.Testing.$mock.withValue(
      .init(
        contentsAtPath: nil,
        createDirectoryAtUrl: {
          URL(filePath: "/tmp/testExecutationShell")
        },
        createFile: false,
        removeItem: {},
      ),
      operation: {
        try ProcessSystem.Process.Testing.$mock.withValue(
          .init(
            run: { results.didRun = true },
            waitUntilExit: {
              results.didWaitUntilExit = true
            },
          ), operation: {
            try executor.execute(script)
          },
        )
      },
    )

    #expect(script.count == 1)
    #expect(script[0].arguments == ["-la"])
    #expect(script[0].currentDirectoryURL == nil)
    #expect(script[0].executableURL == URL(filePath: "/bin/ls"))
    #expect(script[0].environment?["SHELL"] == "/bin/zsh")
    #expect(script[0].environment?["TERM"] == "xterm-256color")

    #expect(results.didRun == true)
    #expect(results.didWaitUntilExit == true)
    #expect(results.didCreateDirectory == false)
    #expect(results.didRemoveDirectory == false)
  }

#endif
@Test func `shell source runs with real temporary file`() throws {
  let processes = try ShellScript.Builder(.production).build("printf 'hello from shell'")
  let output = try ShellScript.Executor(.production).execute(processes)
  #expect(output == "hello from shell")
}

private func executePerl(_ source: String) throws -> String? {
  let process = ProcessSystem.Process(.production, launchStyle: .headless(source))
  process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
  process.arguments = ["-e", source]
  return try ShellScript.Executor(.production).execute(process)
}

@Test func `shell drains large stderr and prefers empty stdout`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  #expect(try executePerl("print STDERR 'e' x 3000000") == "")
}

@Test func `shell preserves large stderr fallback`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  let output = try executePerl("print STDOUT chr(255); print STDERR 'e' x 1500000")
  #expect(output == String(repeating: "e", count: 1_500_000))
}

@Test func `shell does not wait for descendant pipe EOF`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  let start = DispatchTime.now().uptimeNanoseconds
  let output = try executePerl("if (fork() == 0) { sleep 3; exit 0 } print 'direct'")
  let elapsed = DispatchTime.now().uptimeNanoseconds - start
  #expect(output == "direct")
  #expect(elapsed < 2_500_000_000)
}

@Test func `shell captures direct child buffered output`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  let output = try executePerl("if (fork() == 0) { sleep 3; exit 0 } print 'x' x 1000000")
  #expect(output == String(repeating: "x", count: 1_000_000))
}

@Test func `shell rejects oversized stderr and reaps child`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: pidFile) }
  let source = """
  open(my $f, '>', $ARGV[0]) or die $!; print $f $$; close $f; print STDOUT 'valid'; while (1) { print STDERR 'e' x \
  65536 or die $! }
  """
  let process = ProcessSystem.Process(.production, launchStyle: .headless(source))
  process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
  process.arguments = ["-e", source, pidFile.path]
  #expect(throws: ProcessSystem.Process.CaptureError.standardErrorLimitExceeded(limit: 64 * 1024 * 1024)) {
    try ShellScript.Executor(.production).execute(process)
  }
  let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
  #expect(kill(pid, 0) == -1 && errno == ESRCH)
}

@Test func `shell captures stdout at limit`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  let output = try executePerl("alarm 30; binmode STDOUT; print 'x' x (64 * 1024 * 1024) or die $!")
  let value = try #require(output)
  #expect(value.utf8.count == ProcessSystem.Process.standardOutputCaptureLimit)
  #expect(value.utf8.allSatisfy { $0 == 120 })
}

@Test func `shell rejects oversized stdout and reaps child`() throws {
  guard ProcessInfo.processInfo.environment["RUN_PIPE_DEADLOCK_REGRESSION"] == "1" else { return }

  let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: pidFile) }
  let source = """
  alarm 30; open(my $f, '>', $ARGV[0]) or die $!; print $f $$; close $f; binmode STDOUT; while (1) { print STDOUT \
  'x' x 65536 or die $! }
  """
  let process = ProcessSystem.Process(.production, launchStyle: .headless(source))
  process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
  process.arguments = ["-e", source, pidFile.path]
  #expect(throws: ProcessSystem.Process.CaptureError.standardOutputLimitExceeded(limit: 64 * 1024 * 1024)) {
    try ShellScript.Executor(.production).execute(process)
  }
  let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
  #expect(kill(pid, 0) == -1 && errno == ESRCH)
}

#if DEBUG
  @Test func `shell cleans up and preserves launch error`() throws {
    let processes = try ShellScript.Builder(.testing).build("echo hello")
    let results = TestResults()
    FileSystem.FileManager.Testing.$mock.withValue(.init(createFile: true, removeItem: {
      results.didRemoveDirectory = true
      throw ExecutorTestError.cleanup
    })) {
      ProcessSystem.Process.Testing.$mock.withValue(.init(run: { throw ExecutorTestError.launch })) {
        #expect(throws: ExecutorTestError.launch) {
          try ShellScript.Executor(.testing).execute(processes)
        }
      }
    }
    #expect(results.didRemoveDirectory)
  }

  @Test func `executation shell`() throws {
    let builder = ShellScript.Builder(.testing)
    let source = "ls -la"
    let script = try builder.build(source)
    let executor = ShellScript.Executor(.testing)
    let results = TestResults()
    let data = Data("A,B,C".utf8)
    var output: String?

    try FileSystem.FileManager.Testing.$mock.withValue(
      .init(
        contentsAtPath: nil,
        createDirectoryAtUrl: {
          results.didCreateDirectory = true
          return URL(filePath: "/tmp/testExecutationShell with spaces")
        },
        createFile: true,
        removeItem: {
          results.didRemoveDirectory = true
        },
      ),
      operation: {
        try ProcessSystem.Process.Testing.$mock.withValue(
          .init(
            run: { results.didRun = true },
            waitUntilExit: {
              results.didWaitUntilExit = true
            },
          ), operation: {
            try ProcessSystem.FileHandle.Testing.$mock.withValue(.init(readToEnd: data)) {
              output = try executor.execute(script)
            }
          },
        )
      },
    )

    #expect(output == "A,B,C")

    #expect(script.count == 1)
    #expect(script[0].arguments == ["-i", "-l", "/tmp/testExecutationShell with spaces/script"])
    #expect(script[0].currentDirectoryURL == nil)
    #expect(script[0].executableURL == URL(filePath: "/bin/zsh"))
    #expect(script[0].environment?["SHELL"] == "/bin/zsh")
    #expect(script[0].environment?["TERM"] == "xterm-256color")

    #expect(results.didRun == true)
    #expect(results.didWaitUntilExit == true)
    #expect(results.didCreateDirectory == true)
    #expect(results.didRemoveDirectory == true)
  }

#endif
@Test func `inline shell inherits working directory`() throws {
  let expected = URL(fileURLWithPath: Foundation.FileManager.default.currentDirectoryPath)
    .resolvingSymlinksInPath()
    .path
  let processes = try ShellScript.Builder(.production).build("/bin/pwd -P")
  let output = try ShellScript.Executor(.production).execute(processes)
  #expect(output?.trimmingCharacters(in: .newlines) == expected)
}
