import Darwin
import Foundation
import ServiceIPC

@main
enum KC {
  private static let usage = """
    Usage: kc status [--json]
           kc workflow list [--json]
           kc workflow run <workflow-id> [--json]
    """

  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments {
    case ["--help"], ["-h"], ["status", "--help"], ["status", "-h"],
         ["workflow", "list", "--help"], ["workflow", "list", "-h"],
         ["workflow", "run", "--help"], ["workflow", "run", "-h"]:
      print(usage)
    case ["status"], ["status", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.status(at:), printText: printStatus)
    case ["workflow", "list"], ["workflow", "list", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.workflowList(at:), printText: printWorkflows)
    case _ where arguments.starts(with: ["workflow", "run"]):
      runWorkflow(arguments.dropFirst(2))
    default:
      invalidUsage()
    }
  }

  private static func runWorkflow(_ arguments: ArraySlice<String>) {
    guard let id = arguments.first, !id.isEmpty, !id.hasPrefix("-") else { invalidUsage() }
    let options = Array(arguments.dropFirst())
    guard options.isEmpty || options == ["--json"] else { invalidUsage() }
    run(json: !options.isEmpty, request: { try ServiceIPC.runWorkflow(id, at: $0) }) { response in
      guard let outcome = response.workflowRun else { return }
      print(outcome == .succeeded ? "Workflow completed." : "Workflow completed without changing focus.")
    }
  }

  private static func invalidUsage() -> Never {
    write(usage, to: .standardError)
    exit(2)
  }

  private static func run(
    json: Bool, request: (ServiceIPC.Endpoint) throws -> ServiceIPC.Response, printText: (ServiceIPC.Response) -> Void,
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
