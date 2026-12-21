@testable import FileSystem
import Foundation
@testable import ProcessSystem
@testable import ScriptingFeature
import System
import Testing

#if DEBUG
  @Test func `JXA executor headless`() throws {
    let executor = JXA.Executor(.testing)
    let script = FilePath("/tmp/testscript")
    let data = Data("success".utf8)

    try FileSystem.FileManager.Testing.$mock.withValue(.init(fileExistsAtPath: true), operation: {
      try ProcessSystem.FileHandle.Testing.$mock.withValue(.init(readToEnd: data), operation: {
        let (output, processes) = try executor.execute(script)

        #expect(processes.count == 1)
        #expect(processes[0].arguments == ["-l", "JavaScript", "/tmp/testscript"])
        #expect(processes[0].currentDirectoryURL == nil)
        #expect(processes[0].executableURL == URL(filePath: "/usr/bin/osascript"))
        #expect(output == "success")
      })
    })
  }

  @Test func `JXA executor shell`() throws {
    let executor = JXA.Executor(.testing)
    let script = "hello world!"
    let data = Data("success".utf8)

    try FileSystem.FileManager.Testing.$mock.withValue(.init(createFile: true)) {
      try ProcessSystem.FileHandle.Testing.$mock.withValue(.init(readToEnd: data), operation: {
        let (output, processes) = try executor.execute(script)

        #expect(processes.count == 1)
        #expect(processes[0].arguments == ["-l", "JavaScript", "/tmp/script.js"])
        #expect(processes[0].currentDirectoryURL == nil)
        #expect(processes[0].executableURL == URL(filePath: "/usr/bin/osascript"))
        #expect(output == "success")
      })
    }
  }

#endif
@Test func `jxa source runs with real temporary file`() throws {
  let (output, _) = try JXA.Executor(.production).execute("'hello from JXA'")
  #expect(output?.trimmingCharacters(in: .whitespacesAndNewlines) == "hello from JXA")
}

#if DEBUG
  @Test func `jxa cleans up when file creation fails`() {
    let results = TestResults()
    FileSystem.FileManager.Testing.$mock.withValue(.init(createFile: false, removeItem: {
      results.didRemoveDirectory = true
      throw ExecutorTestError.cleanup
    })) {
      #expect(throws: JXA.Error.self) {
        try JXA.Executor(.testing).execute("source")
      }
    }
    #expect(results.didRemoveDirectory)
  }

  @Test func `jxa file path with spaces remains one argument`() throws {
    try FileSystem.FileManager.Testing.$mock.withValue(.init(fileExistsAtPath: true)) {
      let (_, processes) = try JXA.Executor(.testing).execute(FilePath("/tmp/a b; c.js"))
      #expect(processes[0].arguments == ["-l", "JavaScript", "/tmp/a b; c.js"])
    }
  }
#endif
