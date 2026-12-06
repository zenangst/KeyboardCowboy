import Darwin
import Foundation
import ServiceIPC

@main
enum KC {
  private static let usage = """
  Usage: kc status [--json]
         kc window list [--all] [--json]
         kc window focused [--json]
         kc workflow list [--json]
         kc workflow run <workflow-id> [--json]
         kc command list [--json]
         kc command run <command-id> [--json]
         kc command run open.app <bundle-id> [--switch-space] [--json]
         kc command run open.app.in-space <bundle-id> [--json]
         kc command run app.close|app.hide|app.unhide <bundle-id> [--json]
         kc command run open.url <http-or-https-url> [--app <bundle-id>] [--json]
         kc command run open.file <absolute-path-or-file-url> [--app <bundle-id>] [--json]
         kc command run text.insert|text.paste|text.type <text> [--json]
         kc command run shortcut.run <uuid> [--output] [--json]
         kc command run mode.set <mode-id> [--json]
         kc command run mode.clear [--json]
         kc command run space.next|space.previous [--wrap] [--json]
         kc command run space.back [--json]
         kc command run space.desktop <number> [--json]
         kc command run window.move.to-desktop <number> [--json]
         kc command run system.notifications.dismiss [--json]
         kc command run window.focus.last [--across-spaces] [--json]
  """

  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments {
    case ["--help"], ["-h"], ["status", "--help"], ["status", "-h"],
         ["window", "--help"], ["window", "-h"], ["window", "list", "--help"], ["window", "list", "-h"],
         ["window", "focused", "--help"], ["window", "focused", "-h"],
         ["workflow", "--help"], ["workflow", "-h"], ["command", "--help"], ["command", "-h"],
         ["workflow", "list", "--help"], ["workflow", "list", "-h"],
         ["workflow", "run", "--help"], ["workflow", "run", "-h"],
         ["command", "list", "--help"], ["command", "list", "-h"],
         ["command", "run", "--help"], ["command", "run", "-h"]:
      print(usage)
    case ["status"], ["status", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.status(at:), printText: printStatus)
    case ["window", "list"], ["window", "list", "--json"]:
      listWindows(.visible, json: arguments.contains("--json"))
    case ["window", "list", "--all"], ["window", "list", "--all", "--json"], ["window", "list", "--json", "--all"]:
      listWindows(.all, json: arguments.contains("--json"))
    case ["window", "focused"], ["window", "focused", "--json"]:
      listWindows(.focused, json: arguments.contains("--json"))
    case ["workflow", "list"], ["workflow", "list", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.workflowList(at:), printText: printWorkflows)
    case _ where arguments.starts(with: ["workflow", "run"]):
      runWorkflow(arguments.dropFirst(2))
    case ["command", "list"], ["command", "list", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.commandList(at:)) {
        for id in $0.commandList ?? [] { print(id) }
      }
    case _ where arguments.starts(with: ["command", "run"]):
      runCommand(arguments.dropFirst(2))
    default:
      invalidUsage()
    }
  }

  private static func listWindows(_ scope: ServiceIPC.WindowScope, json: Bool) {
    run(json: json, request: { try ServiceIPC.windowList(scope, at: $0) }) { response in
      for window in response.windowList?.windows ?? [] {
        print("\(window.id)\t\(window.pid)\t\(window.app)")
      }
    }
  }

  private static func runCommand(_ arguments: ArraySlice<String>) {
    guard var id = arguments.first, !id.isEmpty, !id.hasPrefix("-") else { invalidUsage() }

    var options = arguments.dropFirst()
    let takesLiteralText: Bool = switch ServiceIPC.CommandID(rawValue: id) {
    case .insertText, .pasteText, .typeText: true
    default: false
    }
    let explicitText = takesLiteralText && options.first == "--" && options.count > 1
    if explicitText { options.removeFirst() }
    let json = options.last == "--json" && (!explicitText || options.count > 1)
    if json { options.removeLast() }
    let includeOutput = id == ServiceIPC.CommandID.runShortcut.rawValue && options.count == 2 && options.last == "--output"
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

    run(json: json, request: {
      try ServiceIPC.runCommand(
        id, argument: argument, applicationBundleID: applicationBundleID, includeOutput: includeOutput, at: $0,
      )
    }) { response in
      if let output = response.commandOutput { FileHandle.standardOutput.write(Data(output.utf8)) }
    }
  }

  private static func runWorkflow(_ arguments: ArraySlice<String>) {
    guard let id = arguments.first, !id.isEmpty, !id.hasPrefix("-") else { invalidUsage() }

    let options = Array(arguments.dropFirst())
    guard options.isEmpty || options == ["--json"] else { invalidUsage() }

    run(json: !options.isEmpty, request: { try ServiceIPC.runWorkflow(id, at: $0) })
  }

  private static func invalidUsage() -> Never {
    write(usage, to: .standardError)
    exit(2)
  }

  private static func run(
    json: Bool, request: (ServiceIPC.Endpoint) throws -> ServiceIPC.Response,
    printText: (ServiceIPC.Response) -> Void = { _ in },
  ) {
    let response = fetch(request)
    if json {
      printJSON(response)
    } else if let error = response.error {
      write(error.localizedDescription, to: .standardError)
    } else {
      printText(response)
    }
    if let error = response.error {
      exit(error == .unavailable ? 3 : 4)
    }
  }

  private static func fetch(
    _ request: (ServiceIPC.Endpoint) throws -> ServiceIPC.Response,
  ) -> ServiceIPC.Response {
    do {
      return try request(.local())
    } catch let failure as ServiceIPC.Failure {
      return .failed(failure)
    } catch {
      return .failed(.transportError)
    }
  }

  private static func printJSON(_ response: ServiceIPC.Response) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
      print(String(decoding: try encoder.encode(response), as: UTF8.self))
    } catch {
      write(ServiceIPC.Failure.invalidResponse.localizedDescription, to: .standardError)
      exit(4)
    }
  }

  private static func printStatus(_ response: ServiceIPC.Response) {
    guard let status = response.status else { return }

    print("Keyboard Cowboy v4 Service \(status.serviceVersion)")
    switch status.configuration {
    case .loading: print("Configuration: loading")
    case .missing: print("Configuration: missing")
    case .loaded: print("Configuration: loaded")
    case .reloadError:
      print("Configuration: reload error" + (status.hasSnapshot ? " (last good snapshot retained)" : ""))
    }
    if let mode = status.keyboardModeID { print("Keyboard mode: \(mode)") }
  }

  private static func printWorkflows(_ response: ServiceIPC.Response) {
    guard let list = response.workflowList else { return }

    if list.isStale {
      write("Configuration reload failed; showing the last good workflow list.", to: .standardError)
    }
    for workflow in list.workflows {
      print("\(workflow.id)\t\(workflow.name)\t\(workflow.isEnabled ? "enabled" : "disabled")")
    }
  }

  private static func write(_ message: String, to stream: FileHandle) {
    stream.write(Data((message + "\n").utf8))
  }
}
