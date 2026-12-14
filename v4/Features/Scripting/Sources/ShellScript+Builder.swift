import Cocoa
import Commands
import FileSystem
import Foundation
import ProcessSystem
import RuntimeEnvironment

public extension ShellScript {
  final class Builder {
    private let env: RuntimeEnvironment.Mode

    init(_ env: RuntimeEnvironment.Mode) {
      self.env = env
    }

    func build(_ source: String, contextEnvironment: [String: String] = [:]) throws -> [ProcessSystem.Process] {
      let process = Process(env, launchStyle: .shell(source))
      setEnvironment(on: process)
      process.environment?.merge(contextEnvironment) { _, value in value }
      configureShell(process, source: source)
      return [process]
    }

    func buildLegacyDirect(_ source: String) throws -> [ProcessSystem.Process] {
      guard let commands = Command.Script.legacyDirectInlineArguments(source) else { throw CocoaError(.executableLoad) }

      // Check each path before starting the list, without changing the chosen launch mode.
      return try commands.map(buildReviewedShellFile)
    }

    func buildReviewedShellFile(_ arguments: [String]) throws -> ProcessSystem.Process {
      let files = Foundation.FileManager.default
      var directory: ObjCBool = false
      guard let path = arguments.first, Command.Script.isAbsoluteExecutablePath(path),
            files.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue,
            files.isExecutableFile(atPath: path) else { throw CocoaError(.executableLoad) }

      let process = Process(env, launchStyle: .headless(path))
      process.executableURL = URL(filePath: path)
      process.arguments = Array(arguments.dropFirst())
      // Direct launches inherit the service environment without shell startup or shell defaults.
      process.environment = ProcessInfo.environment(env)
      return process
    }

    /// Builds a direct executable invocation without parsing a shell command.
    func buildExecutable(at url: URL, arguments: [String]) -> ProcessSystem.Process {
      let process = Process(env, launchStyle: .headless(url.path))
      setEnvironment(on: process)
      process.executableURL = url
      process.arguments = arguments
      return process
    }

    /// Builds a process for an existing script without copying or rewriting it.
    func buildFile(at path: String) throws -> ProcessSystem.Process {
      let expandedPath = (path as NSString).expandingTildeInPath
      guard let data = FileManager(env).contents(atPath: expandedPath) else {
        throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: expandedPath])
      }

      let contents = String(data: data, encoding: .utf8) ?? ""
      let process = Process(env, launchStyle: .headless(contents))
      setEnvironment(on: process)
      configureShell(process, source: contents)
      let name = (expandedPath as NSString).lastPathComponent
      process.arguments?.append(name.hasPrefix("-") ? "./\(name)" : name)
      process.currentDirectoryURL = URL(fileURLWithPath: (expandedPath as NSString).deletingLastPathComponent)
      return process
    }

    // MARK: Private methods

    private func configureShell(_ process: Process, source: String) {
      let hasShebang = source.hasPrefix("#!")
      let arguments: [String]
      let executableURL: URL
      let fallbackShell = ProcessInfo.environment(env)["SHELL", default: "/bin/zsh"]

      if hasShebang, let firstLine = source.split(separator: "\n").first {
        let interpreterLine = firstLine.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = interpreterLine.split(separator: " ").map(String.init)

        if let interpreter = tokens.first {
          executableURL = URL(filePath: interpreter)
          arguments = Array(tokens.dropFirst())
        } else {
          executableURL = URL(filePath: fallbackShell)
          arguments = ["-i", "-l"]
        }
      } else {
        executableURL = URL(filePath: fallbackShell)
        arguments = ["-i", "-l"]
      }

      process.executableURL = executableURL
      process.arguments = arguments
    }

    private func setEnvironment(on process: Process) {
      var environment = ProcessInfo.environment(env)

      environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:" + (environment["PATH"] ?? "")
      environment["SHELL"] = environment["SHELL", default: "/bin/zsh"]
      environment["TERM"] = "xterm-256color"

      process.environment = environment
    }
  }
}
