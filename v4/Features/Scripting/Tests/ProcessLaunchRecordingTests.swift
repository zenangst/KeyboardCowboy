import FileSystem
import Foundation
import ProcessSystem
@testable import ScriptingFeature
import Testing

#if DEBUG
  private final class LaunchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ProcessSystem.Process.LaunchConfiguration] = []

    func record(_ configuration: ProcessSystem.Process.LaunchConfiguration) {
      lock.lock()
      defer { lock.unlock() }
      storage.append(configuration)
    }

    var launches: [ProcessSystem.Process.LaunchConfiguration] {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }
  }

  @Test func `records inline shell configuration at launch`() throws {
    let recorder = LaunchRecorder()
    let processes = try ShellScript.Builder(.testing).build("echo hello")
    try FileSystem.FileManager.Testing.$mock.withValue(.init(
      createDirectoryAtUrl: { URL(filePath: "/tmp/launch path") },
      createFile: true,
    )) {
      try ProcessSystem.Process.Testing.$mock.withValue(.init(observeLaunch: { recorder.record($0) })) {
        _ = try ShellScript.Executor(.testing).execute(processes)
      }
    }
    let launch = try #require(recorder.launches.first)
    #expect(recorder.launches.count == 1)
    #expect(launch.executableURL == URL(filePath: "/bin/zsh"))
    #expect(launch.arguments == ["-i", "-l", "/tmp/launch path/script"])
    #expect(launch.currentDirectoryURL == nil)
    #expect(launch.environment?["TERM"] == "xterm-256color")
    #expect(launch.environment?["SHELL"] == "/bin/zsh")
  }

  @Test func `failed inline file creation does not launch`() throws {
    let recorder = LaunchRecorder()
    let processes = try ShellScript.Builder(.testing).build("echo hello")
    FileSystem.FileManager.Testing.$mock.withValue(.init(createFile: false)) {
      ProcessSystem.Process.Testing.$mock.withValue(.init(observeLaunch: { recorder.record($0) })) {
        #expect(throws: (any Error).self) {
          try ShellScript.Executor(.testing).execute(processes)
        }
      }
    }
    #expect(recorder.launches.isEmpty)
  }

  @Test(arguments: [[:], ["USER": "fixture", "PATH": "/fixture/bin", "HOME": "/fixture/home"]])
  @MainActor func `reviewed legacy absolute commands launch directly in order`(
    environment: [String: String],
  ) async throws {
    let directory = Foundation.FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Foundation.FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? Foundation.FileManager.default.removeItem(at: directory) }
    let client = directory.appending(path: "fixture-client")
    try Foundation.FileManager.default.createSymbolicLink(
      at: client,
      withDestinationURL: URL(filePath: "/usr/bin/true"),
    )
    let script = directory.appending(path: "fixture-script")
    try "#!/bin/sh\nprintf fixture".write(to: script, atomically: true, encoding: .utf8)
    try Foundation.FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let nonExecutable = directory.appending(path: "fixture-nonexecutable")
    try Data().write(to: nonExecutable)
    let source = "\(client.path)  --first literal; \(script.path) --second; "
    let dispatcher = ScriptCommandDispatcher(.testing)
    let recorder = LaunchRecorder()
    try await ProcessSystem.Process.Testing.$mock.withValue(.init(observeLaunch: { recorder.record($0) })) {
      try await ProcessSystem.ProcessInfo.Testing.$mock.withValue(environment) {
        for rejected in [
          "\(client.path); \(directory.path)/missing",
          "\(nonExecutable.path)",
          "\(directory.path)",
          "\(client.path) | cat",
        ] {
          await #expect(throws: CocoaError.self) {
            try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: true) { rejected }
          }
        }
        #expect(recorder.launches.isEmpty)
        _ = try await dispatcher.executeReviewedInlineShell(usesLegacyDirectShell: true) { source }
      }
    }
    let launches = recorder.launches
    #expect(launches.map(\.executableURL) == [client, script])
    #expect(launches.map(\.arguments) == [["--first", "literal"], ["--second"]])
    #expect(launches.allSatisfy { $0.environment == environment && $0.currentDirectoryURL == nil })
  }

  @Test @MainActor func `executable shell file launches only the approved path and never retries a failed interpreter`(
  ) async throws {
    let helper = Foundation.FileManager.default.temporaryDirectory.appending(path: "fixture \(UUID())")
    try Data("#!/bin/sh\n# synthetic file\n".utf8).write(to: helper)
    defer { try? Foundation.FileManager.default.removeItem(at: helper) }
    let arguments = [helper.path, "one argument"]
    let dispatcher = ScriptCommandDispatcher(.testing)
    let recorder = LaunchRecorder()
    await ProcessSystem.Process.Testing.$mock.withValue(.init(
      observeLaunch: { recorder.record($0) },
      run: { throw CocoaError(.executableLoad) },
    )) {
      await #expect(throws: (any Error).self) { try await dispatcher.executeReviewedInlineShell(
        usesLegacyDirectShell: false,
        executableShellArguments: arguments,
      ) { helper.path } }
    }
    #expect(recorder.launches.isEmpty)
    try Foundation.FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    await ProcessSystem.Process.Testing.$mock.withValue(.init(
      observeLaunch: { recorder.record($0) },
      run: { throw CocoaError(.executableLoad) },
    )) {
      await #expect(throws: (any Error).self) { try await dispatcher.executeReviewedInlineShell(
        usesLegacyDirectShell: false,
        executableShellArguments: arguments,
      ) { helper.path } }
    }
    #expect(recorder.launches.map(\.executableURL) == [helper])
    #expect(recorder.launches.first?.arguments == ["one argument"])
  }
#endif
