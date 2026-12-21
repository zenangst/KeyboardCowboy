import Darwin
import Foundation
import ServiceIPC

extension KeyboardCowboyCLI {
  static func runCommand(_ arguments: ArraySlice<String>) {
    guard var id = arguments.first, !id.isEmpty, !id.hasPrefix("-") else { invalidUsage() }

    let takesLiteralText = switch ServiceIPC.CommandID(rawValue: id) {
    case .insertText, .pasteText, .typeText: true
    default: false
    }
    var (options, runOptions) = splitOptions(arguments.dropFirst(), takesLiteralText: takesLiteralText)
    let includeOutput = id == ServiceIPC.CommandID.runShortcut.rawValue
      && options.count == 2 && options.last == "--output"
    guard !includeOutput || !runOptions.detach else { invalidUsage() }

    if includeOutput { options.removeLast() }
    if id == ServiceIPC.CommandID.openApp.rawValue, options.count == 2, options.last == "--switch-space" {
      id = ServiceIPC.CommandID.openAppInSpace.rawValue
      options.removeLast()
    }
    let command = ServiceIPC.CommandID(rawValue: id)
    var applicationBundleID: String?
    if command?.supportsApplicationBundleID == true, options.count == 3, options.dropFirst().first == "--app" {
      guard let bundleID = options.last, !bundleID.isEmpty, !bundleID.hasPrefix("-") else { invalidUsage() }

      applicationBundleID = bundleID
      options.removeLast(2)
    }
    let argument = validatedArgument(options, for: command, takesLiteralText: takesLiteralText)

    run(json: runOptions.json, submittedRunID: runOptions.requestID, request: {
      try ServiceIPC.runCommand(
        id, argument: argument, applicationBundleID: applicationBundleID, includeOutput: includeOutput,
        detach: runOptions.detach, requestID: runOptions.requestID, requireTracking: runOptions.hasExplicitRunID,
        at: $0,
      )
    }, printText: { response in
      if runOptions.detach {
        printRun(response)
      } else if let output = response.commandOutput {
        FileHandle.standardOutput.write(Data(output.utf8))
      }
    })
  }

  private static func splitOptions(
    _ arguments: ArraySlice<String>, takesLiteralText: Bool,
  ) -> (ArraySlice<String>, RunOptions) {
    var options = arguments
    let explicitText = takesLiteralText && options.first == "--" && options.count > 1
    if explicitText { options.removeFirst() }
    // Keep the legacy `--json --json` spelling; otherwise require `--` for literal run options.
    let legacyJSON = options.elementsEqual(["--json", "--json"])
    if takesLiteralText, !explicitText, let first = options.first, RunOptions.isFlag(first), !legacyJSON {
      invalidUsage()
    }
    let suffixStart = options.dropFirst(takesLiteralText ? 1 : 0).firstIndex(where: RunOptions.isFlag)
      ?? options.endIndex
    return (options[..<suffixStart], RunOptions(options[suffixStart...]))
  }

  private static func validatedArgument(
    _ options: ArraySlice<String>, for command: ServiceIPC.CommandID?, takesLiteralText: Bool,
  ) -> String? {
    let argument = options.first
    guard options.count <= 1, command?.acceptsArgument(argument) ?? options.isEmpty else { invalidUsage() }

    if let argument, command?.requiresArgument == true {
      guard !argument.isEmpty else { invalidUsage() }

      if !takesLiteralText {
        // These flags cannot supply a missing operand; text commands can take them literally.
        guard !["--json", "--output", "--switch-space", "--app", "--wrap", "--across-spaces", "--help", "-h"]
          .contains(argument) else { invalidUsage() }
      }
    }

    return argument
  }

  static func runWorkflow(_ arguments: ArraySlice<String>) {
    guard let id = arguments.first, !id.isEmpty, !id.hasPrefix("-") else { invalidUsage() }

    let options = RunOptions(arguments.dropFirst())
    run(json: options.json, submittedRunID: options.requestID, request: {
      try ServiceIPC.runWorkflow(
        id, detach: options.detach, requestID: options.requestID, requireTracking: options.hasExplicitRunID, at: $0,
      )
    }, printText: { response in
      if options.detach { printRun(response) }
    })
  }

  private struct RunOptions {
    let json: Bool
    let detach: Bool
    let requestID: UUID
    let hasExplicitRunID: Bool

    init(_ arguments: ArraySlice<String>) {
      var options = arguments
      var json = false
      var detach = false
      var requestID: UUID?
      while let flag = options.popFirst() {
        switch flag {
        case "--json" where !json: json = true
        case "--detach" where !detach: detach = true
        case "--run-id" where requestID == nil:
          guard let value = options.popFirst(), let id = UUID(uuidString: value) else { invalidUsage() }

          requestID = id
        default: invalidUsage()
        }
      }
      self.json = json
      self.detach = detach
      self.requestID = requestID ?? UUID()
      hasExplicitRunID = requestID != nil
    }

    static func isFlag(_ argument: String) -> Bool {
      switch argument {
      case "--json", "--detach", "--run-id": true
      default: false
      }
    }
  }

  static func manageRun(_ arguments: ArraySlice<String>, cancel: Bool) {
    guard let id = arguments.first.flatMap(UUID.init(uuidString:)),
          arguments.count == 1 || (arguments.count == 2 && arguments.last == "--json") else { invalidUsage() }

    run(json: arguments.count == 2, cancellationTarget: cancel ? id : nil, request: {
      if cancel { return try ServiceIPC.cancelRun(id, at: $0) }
      return try ServiceIPC.runStatus(id, at: $0)
    }, printText: printRun)
  }
}
