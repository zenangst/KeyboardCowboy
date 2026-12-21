import Darwin
import Foundation
import ServiceIPC

@main
enum KeyboardCowboyCLI {
  private static let usage = """
  Usage: kc status [--json]
         kc window list [--all] [--json]
         kc window list --display <display-id> [--json]
         kc window list --space <space-id> [--json]
         kc window get <window-id> [--json]
         kc window get <window-id> --fields <comma-separated-field-names> [--json]
         kc window get current [--json]
         kc window get mouse [--json]
         kc window focused [--json]
         kc display list [--json]
         kc display list --space <space-id> [--json]
         kc display list --window <window-id> [--json]
         kc display get <display-id> [--json]
         kc display get current [--json]
         kc display get index:N [--json]
         kc display get first|last|prev|next [--json]
         kc display get north|east|south|west|mouse [--json]
         kc space list [--json]
         kc space list --display <display-id> [--json]
         kc space list --window <window-id> [--json]
         kc space get <space-id> [--json]
         kc space get current [--json]
         kc space get index:N [--json]
         kc space get first|last|prev|next [--json]
         kc space get mouse [--json]
         kc workflow list [--json]
         kc workflow run <workflow-id> [--detach] [--run-id <uuid>] [--json]
         kc run status <run-id> [--json]
         kc run cancel <run-id> [--json]
         kc command list [--json]
         kc command run <command-id> [--detach] [--run-id <uuid>] [--json]
         kc command run open.app <bundle-id> [--switch-space] [--json]
         kc command run open.app.in-space <bundle-id> [--json]
         kc command run app.close|app.hide|app.unhide <bundle-id> [--json]
         kc command run open.url <http-or-https-url> [--app <bundle-id>] [--json]
         kc command run open.file <absolute-path-or-file-url> [--app <bundle-id>] [--json]
         kc command run text.insert|text.paste|text.type <text> [--json]
         kc command run shortcut.run <uuid> [--output] [--json]
         kc command run mode.set <mode-id> [--json]
         kc command run mode.clear [--json]
         kc command run space.next [--wrap] [--json]
         kc command run space.previous [--wrap] [--json]
         kc command run space.back [--json]
         kc command run space.desktop <number> [--json]
         kc command run window.move.to-desktop <number> [--json]
         kc command run system.notifications.dismiss [--json]
         kc command run system.notifications.open|system.notifications.openDetails [--json]
         kc command run window.focus.last [--across-spaces] [--json]

   Supported command IDs:
     \(ServiceIPC.CommandID.allCases.map(\.rawValue).joined(separator: ", "))

  Bare numbers and list filters take positive native IDs in decimal.
  For display and space get, index:N selects a one-based position. Displays
  use native arrangement order; Spaces use Mission Control order across
  displays, including fullscreen Spaces. N is a positive decimal UInt32.
  first and last select the endpoints of the same order. prev and next select
  the neighbor of the current display or Space without wrapping.
  Index and ordered lookups require macOS 27 and Service support.
  Filtered window lists include off-screen windows; --all is only for the
  unfiltered window list.
  Inventory queries use tab-separated columns without headers by default.
  Window: ID, PID, app.
  Display: ID, UUID, x, y, width, height.
  Space: display identifier, display ID, display UUID, current space ID, space ID,
         space UUID, type, desktop number, fullscreen, visible.
  Unknown inventory values are empty.

  Append --fields <comma-separated-field-names> [--json] to any display, space,
  or window list form, after any selector or --all. Use distinct field names:
    Display: id, uuid, frame, index, hasFocus, spaceIDs
    Space: id, uuid, type, desktopNumber, isFullscreen, isVisible,
           displayIdentifier, displayID, displayUUID, currentSpaceID, index, hasFocus
    Window: id, pid, app, bundleID, frame, layer, isOnScreen, spaceIDs
  index uses the same verified order as get index:N, even on filtered lists.
  It is null when unavailable and does not change row order.
  hasFocus identifies the verified active menu-bar display or globally active
  Space. It is null when the current identity is unavailable.
  Display spaceIDs lists the raw managed Space IDs in native group order,
  or null when the display's Space group cannot be verified.
  Projected lists print one headerless tab-separated line per result, with JSON
  values (including null) in the order requested. --json prints the response envelope.

  Window details accept a comma-separated list of distinct field names:
    \(ServiceIPC.WindowField.allCases.map(\.rawValue).joined(separator: ", "))
  Only requested fields are read. Without --json, each line is a field name,
  a tab, and a JSON value (including null), in the order requested.
  displayID is the verified managed display on macOS 27, or null if unknown.
  canMove and canResize report whether Accessibility can set position and size.

  Workflow and command runs wait by default. Add --detach to return the run ID
  and state without waiting, and --run-id <uuid> to choose the run ID.
  Both options require a Service that supports run tracking.
  Put these options and --json after the operands and command-specific options.
  --detach cannot be used with --output.
  If a run outcome is unknown, do not resubmit the effect. When a run ID is
  available, inspect it with `kc run status <run-id>`.
  To pass a run option as literal Text, put -- before it, e.g.:
    kc command run text.insert -- --json --detach
  """

  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if requestsHelp(arguments) {
      print(usage)
      return
    }

    switch arguments {
    case ["status"], ["status", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.status(at:), printText: printStatus)
    case _ where ["window", "display", "space"].contains(arguments.first ?? ""):
      inventory(arguments)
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
    case _ where arguments.starts(with: ["run", "status"]) || arguments.starts(with: ["run", "cancel"]):
      manageRun(arguments.dropFirst(2), cancel: arguments[1] == "cancel")
    default:
      invalidUsage()
    }
  }

  private static func requestsHelp(_ arguments: [String]) -> Bool {
    guard arguments.last == "--help" || arguments.last == "-h" else { return false }

    switch Array(arguments.dropLast()) {
    case [], ["status"], ["window"], ["display"], ["space"], ["workflow"], ["command"], ["run"],
         ["window", "list"], ["display", "list"], ["space", "list"], ["workflow", "list"], ["command", "list"],
         ["window", "get"], ["display", "get"], ["space", "get"],
         ["window", "get", "current"], ["display", "get", "current"], ["space", "get", "current"],
         ["window", "get", "mouse"], ["space", "get", "mouse"],
         ["window", "focused"], ["workflow", "run"], ["command", "run"], ["run", "status"], ["run", "cancel"]:
      return true
    default:
      return arguments.count == 4 && (arguments[0] == "display" || arguments[0] == "space")
        && arguments[1] == "get" && (ServiceIPC.OrderedSelector(rawValue: arguments[2]) != nil
          || (arguments[0] == "display" && ServiceIPC.DisplayPosition(rawValue: arguments[2]) != nil))
    }
  }

  static func invalidUsage() -> Never {
    write(usage, to: .standardError)
    exit(2)
  }

  static func run(
    json: Bool, submittedRunID: UUID? = nil, cancellationTarget: UUID? = nil,
    request: (ServiceIPC.Endpoint) throws -> ServiceIPC.Response,
    printText: (ServiceIPC.Response) -> Void = { _ in },
  ) {
    let response = fetch(request)
    if let error = response.error {
      let uncertainRunID: UUID? = switch error {
      case .workflowOutcomeUnknown, .commandOutcomeUnknown, .responseTooLarge: submittedRunID ?? cancellationTarget
      case .timedOut, .invalidResponse, .transportError, .protocolMismatch: cancellationTarget
      default: nil
      }
      if json {
        if let uncertainRunID, cancellationTarget != nil {
          printJSON(UncertainCancellation(response: response, runID: uncertainRunID))
        } else if let uncertainRunID, response.requestID == nil {
          printJSON(ServiceIPC.Response.failed(error, requestID: uncertainRunID))
        } else {
          printJSON(response)
        }
      } else {
        let runID = uncertainRunID.map {
          "\nRun ID: \($0.uuidString)\nDo not resubmit. Check with: kc run status \($0.uuidString)"
        } ?? ""
        write(error.localizedDescription + runID, to: .standardError)
      }
      exit(error == .unavailable ? 3 : 4)
    }
    if json {
      printJSON(response)
    } else {
      printText(response)
    }
  }

  private struct UncertainCancellation: Encodable {
    let response: ServiceIPC.Response
    let runID: UUID

    private enum CodingKeys: String, CodingKey { case runID }

    func encode(to encoder: Encoder) throws {
      try response.encode(to: encoder)
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(runID, forKey: .runID)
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

  private static func printJSON(_ response: some Encodable) {
    print(jsonString(response))
  }

  static func jsonString(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
      guard let json = try String(data: encoder.encode(value), encoding: .utf8) else {
        throw ServiceIPC.Failure.invalidResponse
      }

      return json
    } catch {
      write(ServiceIPC.Failure.invalidResponse.localizedDescription, to: .standardError)
      exit(4)
    }
  }

  static func printRun(_ response: ServiceIPC.Response) {
    guard let run = response.run else { return }

    print("\(run.id.uuidString)\t\(run.state.rawValue)")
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
