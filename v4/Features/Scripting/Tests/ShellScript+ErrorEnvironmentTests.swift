@testable import FileSystem
import Foundation
@testable import ProcessSystem
@testable import ScriptingFeature
import Testing

#if DEBUG
  private enum ShellBoundaryError: Error {
    case directory, launch, cleanup
  }

  @Test func `shell creation failure does not launch and preserves original error`() throws {
    let processes = try ShellScript.Builder(.testing).build("echo hello")
    FileSystem.FileManager.Testing.$mock.withValue(.init(createFile: false, removeItem: {
      throw ShellBoundaryError.cleanup
    })) {
      ProcessSystem.Process.Testing.$mock.withValue(.init(run: { throw ShellBoundaryError.launch })) {
        #expect(throws: ShellScript.Executor.Error.createFileFailed) {
          try ShellScript.Executor(.testing).execute(processes)
        }
      }
    }
  }

  @Test func `shell cleanup failure after success is reported`() throws {
    let processes = try ShellScript.Builder(.testing).build("echo hello")
    FileSystem.FileManager.Testing.$mock.withValue(.init(createFile: true, removeItem: {
      throw ShellBoundaryError.cleanup
    })) {
      ProcessSystem.Process.Testing.$mock.withValue(.init(run: {}, waitUntilExit: {})) {
        #expect(throws: ShellBoundaryError.cleanup) {
          try ShellScript.Executor(.testing).execute(processes)
        }
      }
    }
  }

  @Test func `shell directory creation failure is reported`() throws {
    let processes = try ShellScript.Builder(.testing).build("echo hello")
    FileSystem.FileManager.Testing.$mock.withValue(.init(createDirectoryAtUrl: {
      throw ShellBoundaryError.directory
    }, createFile: true, removeItem: { throw ShellBoundaryError.cleanup })) {
      ProcessSystem.Process.Testing.$mock.withValue(.init(run: { throw ShellBoundaryError.launch })) {
        #expect(throws: ShellBoundaryError.directory) {
          try ShellScript.Executor(.testing).execute(processes)
        }
      }
    }
  }

  @Test func `shell builders apply environment consistently`() throws {
    try ProcessSystem.ProcessInfo.Testing.$mock.withValue([
      "PATH": "/custom/bin", "SHELL": "/bin/bash", "TERM": "original", "CUSTOM": "value",
    ]) {
      let builder = ShellScript.Builder(.testing)
      let file = try FileSystem.FileManager.Testing.$mock.withValue(.init(contentsAtPath: Data())) {
        try builder.buildFile(at: "/example/script")
      }
      let processes = try builder.build("echo hello") + [
        builder.buildExecutable(at: URL(fileURLWithPath: "/bin/echo"), arguments: []),
        file,
      ]
      for process in processes {
        #expect(process.environment?["PATH"] == "/usr/local/bin:/opt/homebrew/bin:/custom/bin")
        #expect(process.environment?["SHELL"] == "/bin/bash")
        #expect(process.environment?["TERM"] == "xterm-256color")
        #expect(process.environment?["CUSTOM"] == "value")
      }
      #expect(processes[0].executableURL == URL(fileURLWithPath: "/bin/bash"))
      #expect(processes[2].executableURL == URL(fileURLWithPath: "/bin/bash"))
    }
  }

  @Test(arguments: [false, true]) func `shell builder defaults missing or empty path`(empty: Bool) throws {
    let environment = empty ? ["PATH": ""] : [:]
    try ProcessSystem.ProcessInfo.Testing.$mock.withValue(environment) {
      let process = try #require(ShellScript.Builder(.testing).build("echo hello").first)
      #expect(process.environment?["PATH"] == "/usr/local/bin:/opt/homebrew/bin:")
      #expect(process.environment?["SHELL"] == "/bin/zsh")
      #expect(process.environment?["TERM"] == "xterm-256color")
      #expect(process.executableURL == URL(fileURLWithPath: "/bin/zsh"))
      #expect(process.arguments == ["-i", "-l"])
    }
  }
#endif
