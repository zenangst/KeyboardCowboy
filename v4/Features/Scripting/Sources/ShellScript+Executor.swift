import FileSystem
import Foundation
import ProcessSystem
import RuntimeEnvironment

extension ShellScript {
  final class Executor {
    enum Error: Swift.Error {
      case createFileFailed
      case invalidStandardOutput
    }

    let env: RuntimeEnvironment.Mode
    let dependentOutput: Bool

    init(_ env: RuntimeEnvironment.Mode, dependentOutput: Bool = false) {
      self.env = env
      self.dependentOutput = dependentOutput
    }

    func executeFile(at path: String) throws -> String? {
      try Task.checkCancellation()
      return try execute(ShellScript.Builder(env).buildFile(at: path))
    }

    func execute(_ processes: [Process], continueAfterNonzeroExit: Bool = false) throws -> String? {
      try Task.checkCancellation()
      var output = ""
      for (index, process) in processes.enumerated() {
        try Task.checkCancellation()
        // A semicolon still launches the next command after a nonzero exit; the last status is reported.
        if let pOutput = try execute(
          process,
          allowNonzeroExit: !dependentOutput && continueAfterNonzeroExit && index < processes.count - 1,
        ) {
          output.append(pOutput)
        }
      }

      try Task.checkCancellation()
      return output
    }

    func execute(_ process: Process, allowNonzeroExit: Bool = false) throws -> String? {
      try Task.checkCancellation()
      let output: String?

      switch process.launchStyle {
      case .headless:
        output = try run(process, allowNonzeroExit: allowNonzeroExit)
      case .shell:
        let fileManager = FileManager(env)
        let directoryPath = try (fileManager.createTemporaryDirectory().path as NSString)
          .expandingTildeInPath
        let tempPath = (directoryPath as NSString).appendingPathComponent("script")

        let data = process.source.data(using: .utf8)
        process.arguments?.append(tempPath)

        do {
          try Task.checkCancellation()
          guard fileManager.createFile(atPath: tempPath, contents: data) else {
            throw Error.createFileFailed
          }

          output = try run(process, allowNonzeroExit: allowNonzeroExit)
        } catch {
          try? fileManager.removeItem(atPath: directoryPath)
          try Task.checkCancellation()
          throw error
        }

        try fileManager.removeItem(atPath: directoryPath)
      }

      return output
    }

    // MARK: Private methods

    private func run(_ process: Process, allowNonzeroExit: Bool) throws -> String? {
      let standardOutput = Pipe(env)
      let standardError = Pipe(env)
      process.standardOutput = standardOutput
      process.standardError = standardError

      let captured = try process.runAndCaptureOutput(requireCompleteOutput: dependentOutput)

      try Task.checkCancellation()
      if process.terminationReason != .exit || (!allowNonzeroExit && process.terminationStatus != 0) {
        throw ScriptProcessError(
          status: process.terminationStatus,
          reason: process.terminationReason == .uncaughtSignal ? .signal : .exit,
          stdout: captured.stdout ?? Data(),
          stderr: captured.stderr ?? Data(),
        )
      }

      let decoded = captured.stdout.flatMap { String(data: $0, encoding: .utf8) }
      if dependentOutput, decoded?.utf8.contains(0) != false { throw Error.invalidStandardOutput }

      let output: String
      if let rawOutput = decoded {
        let ansiEscapePattern = "\u{001B}\\[[0-?]*[ -/]*[@-~]"
        let regex = try NSRegularExpression(pattern: ansiEscapePattern, options: [])
        let range = NSRange(rawOutput.startIndex..., in: rawOutput)
        let cleanOutput = regex.stringByReplacingMatches(in: rawOutput, options: [], range: range, withTemplate: "")
        output = cleanOutput
      } else if let errorOutput = captured.stderr {
        output = String(data: errorOutput, encoding: .utf8) ?? ""
      } else {
        output = ""
      }

      return output
    }
  }
}
