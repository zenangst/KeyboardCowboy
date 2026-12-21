@testable import FileSystem
import Foundation
@testable import ProcessSystem
@testable import ScriptingFeature
import Testing

#if DEBUG
  @Test func `shell file read failure does not launch`() async {
    let path = "~/missing script.sh"
    await confirmation("Shell is never launched", expectedCount: 0) { launched in
      FileSystem.FileManager.Testing.$mock.withValue(.init(contentsAtPath: nil)) {
        ProcessSystem.Process.Testing.$mock.withValue(.init(run: { launched() }, waitUntilExit: {})) {
          let error = #expect(throws: CocoaError.self) {
            try ShellScript.Executor(.testing).executeFile(at: path)
          }
          #expect(error?.code == .fileReadUnknown)
          #expect(error?.filePath == (path as NSString).expandingTildeInPath)
        }
      }
    }
  }

  @Test(arguments: [true, false]) func `shell file uses original path and interpreter`(shebang: Bool) async throws {
    let path = "/tmp/Example Folder/script with spaces.sh"
    let contents = shebang ? "#!/bin/bash -e -u\necho hello" : "echo hello"
    try await confirmation("Original file is executed once") { ran in
      try ProcessSystem.ProcessInfo.Testing.$mock.withValue(["SHELL": "/bin/zsh", "PATH": "/usr/bin"]) {
        try FileSystem.FileManager.Testing.$mock.withValue(.init(
          contentsAtPath: Data(contents.utf8),
          createDirectoryAtUrl: {
            Issue.record("File execution must not create a temporary directory"); return URL(filePath: "/tmp")
          },
          removeItem: { Issue.record("File execution must not remove the original file") },
        )) {
          let process = try ShellScript.Builder(.testing).buildFile(at: path)
          #expect(process.executableURL == URL(filePath: shebang ? "/bin/bash" : "/bin/zsh"))
          #expect(process.arguments == (shebang ? ["-e", "-u", "script with spaces.sh"] : [
            "-i",
            "-l",
            "script with spaces.sh",
          ]))
          #expect(process.currentDirectoryURL == URL(filePath: "/tmp/Example Folder"))
          #expect(process.environment?["TERM"] == "xterm-256color")
          #expect(process.environment?["PATH"] == "/usr/local/bin:/opt/homebrew/bin:/usr/bin")
          try ProcessSystem.Process.Testing.$mock.withValue(.init(run: { ran() }, waitUntilExit: {})) {
            _ = try ShellScript.Executor(.testing).executeFile(at: path)
          }
        }
      }
    }
  }

  @Test(arguments: [Data(), Data([0xFF])])
  func `shell file without decodable shebang uses fallback shell`(contents: Data) throws {
    try FileSystem.FileManager.Testing.$mock.withValue(.init(contentsAtPath: contents)) {
      let process = try ShellScript.Builder(.testing).buildFile(at: "/tmp/-script.sh")
      #expect(process.arguments == ["-i", "-l", "./-script.sh"])
    }
  }
#endif

@Test func `shell file executes original in its own directory`() throws {
  let directory = Foundation.FileManager.default
    .temporaryDirectory
    .appendingPathComponent("scripting file test \(UUID().uuidString)", isDirectory: true)
  try Foundation.FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? Foundation.FileManager.default.removeItem(at: directory) }
  let script = directory.appendingPathComponent("-script with spaces.sh")
  try "#!/bin/sh\nprintf '%s\\n%s' \"$PWD\" \"$0\"".write(to: script, atomically: true, encoding: .utf8)

  let output = try ShellScript.Executor(.production).executeFile(at: script.path)
  let lines = try #require(output).split(separator: "\n", omittingEmptySubsequences: false)
  #expect(lines.count == 2)
  let outputPath = try #require(lines.first).description
  #expect(lines.last == "./-script with spaces.sh")
  let actual = try Foundation.FileManager.default.attributesOfItem(atPath: outputPath)
  let expected = try Foundation.FileManager.default.attributesOfItem(atPath: directory.path)
  #expect(actual[.systemNumber] as? NSNumber == expected[.systemNumber] as? NSNumber)
  #expect(actual[.systemFileNumber] as? NSNumber == expected[.systemFileNumber] as? NSNumber)
  #expect(Foundation.FileManager.default.fileExists(atPath: script.path))
}
