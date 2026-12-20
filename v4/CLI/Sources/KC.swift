import Darwin
import Foundation
import ServiceIPC

@main
enum KC {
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
    case _ where ["display", "space", "window"].contains(arguments.first ?? "")
      && arguments.dropFirst().first == "list" && arguments.contains("--fields"):
      projectInventory(arguments)
    case ["window", "list"], ["window", "list", "--json"]:
      listWindows(.visible, json: arguments.contains("--json"))
    case ["window", "list", "--all"], ["window", "list", "--all", "--json"], ["window", "list", "--json", "--all"]:
      listWindows(.all, json: arguments.contains("--json"))
    case _ where arguments.starts(with: ["window", "list", "--display"]):
      runQuery(arguments.dropFirst(3), request: ServiceIPC.windowList(onDisplay:at:), printText: printWindows)
    case _ where arguments.starts(with: ["window", "list", "--space"]):
      runQuery(arguments.dropFirst(3), request: ServiceIPC.windowList(onSpace:at:), printText: printWindows)
    case ["window", "get", "current"], ["window", "get", "current", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.windowCurrent(at:), printText: printWindows)
    case ["window", "get", "mouse"], ["window", "get", "mouse", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.windowMouse(at:), printText: printWindows)
    case _ where arguments.starts(with: ["window", "get"]) && arguments.dropFirst(3).first == "--fields":
      getWindowDetails(arguments.dropFirst(2))
    case _ where arguments.starts(with: ["window", "get"]):
      runQuery(arguments.dropFirst(2), request: ServiceIPC.windowGet(_:at:), printText: printWindows)
    case ["window", "focused"], ["window", "focused", "--json"]:
      listWindows(.focused, json: arguments.contains("--json"))
    case ["display", "list"], ["display", "list", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.displayList(at:), printText: printDisplays)
    case _ where arguments.starts(with: ["display", "list", "--space"]):
      runQuery(arguments.dropFirst(3), request: ServiceIPC.displayList(onSpace:at:), printText: printDisplays)
    case _ where arguments.starts(with: ["display", "list", "--window"]):
      runQuery(arguments.dropFirst(3), request: ServiceIPC.displayList(onWindow:at:), printText: printDisplays)
    case ["display", "get", "current"], ["display", "get", "current", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.displayCurrent(at:), printText: printDisplays)
    case _ where arguments.starts(with: ["display", "get"]):
      runQuery(
        arguments.dropFirst(2), request: ServiceIPC.displayGet(_:at:),
        atIndex: ServiceIPC.displayAtIndex(_:at:), ordered: ServiceIPC.displayOrdered(_:at:),
        position: ServiceIPC.displayPosition(_:at:), printText: printDisplays,
      )
    case ["space", "list"], ["space", "list", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.spaceList(at:), printText: printSpaces)
    case _ where arguments.starts(with: ["space", "list", "--display"]):
      runQuery(arguments.dropFirst(3), request: ServiceIPC.spaceList(onDisplay:at:), printText: printSpaces)
    case _ where arguments.starts(with: ["space", "list", "--window"]):
      runQuery(arguments.dropFirst(3), request: ServiceIPC.spaceList(forWindow:at:), printText: printSpaces)
    case ["space", "get", "current"], ["space", "get", "current", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.spaceCurrent(at:), printText: printSpaces)
    case ["space", "get", "mouse"], ["space", "get", "mouse", "--json"]:
      run(json: arguments.contains("--json"), request: ServiceIPC.spaceMouse(at:), printText: printSpaces)
    case _ where arguments.starts(with: ["space", "get"]):
      runQuery(
        arguments.dropFirst(2), request: ServiceIPC.spaceGet(_:at:),
        atIndex: ServiceIPC.spaceAtIndex(_:at:), ordered: ServiceIPC.spaceOrdered(_:at:),
        printText: printSpaces,
      )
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
    case _ where arguments.starts(with: ["run", "status"]):
      manageRun(arguments.dropFirst(2), cancel: false)
    case _ where arguments.starts(with: ["run", "cancel"]):
      manageRun(arguments.dropFirst(2), cancel: true)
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

  private static func listWindows(_ scope: ServiceIPC.WindowScope, json: Bool) {
    run(json: json, request: { try ServiceIPC.windowList(scope, at: $0) }, printText: printWindows)
  }

  private static func projectInventory(_ arguments: [String]) {
    guard let fieldsIndex = arguments.firstIndex(of: "--fields") else { invalidUsage() }

    let options = arguments[(fieldsIndex + 1)...]
    guard options.count == 1 || (options.count == 2 && options.last == "--json"),
          let names = options.first else { invalidUsage() }

    let fields = names.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
    let selector = arguments[..<fieldsIndex]
    let query: ServiceIPC.InventoryListQuery? = switch Array(selector) {
    case ["display", "list"]: .displays
    case ["space", "list"]: .spaces
    case ["window", "list"]: .windows(all: false)
    case ["window", "list", "--all"]: .windows(all: true)
    default:
      switch Array(selector.dropLast()) {
      case ["display", "list", "--space"]: selectorID(selector.last).map(ServiceIPC.InventoryListQuery.displaysOnSpace)
      case ["display", "list", "--window"]: selectorID(selector.last)
        .map(ServiceIPC.InventoryListQuery.displaysOnWindow)
      case ["space", "list", "--display"]: selectorID(selector.last).map(ServiceIPC.InventoryListQuery.spacesOnDisplay)
      case ["space", "list", "--window"]: selectorID(selector.last).map(ServiceIPC.InventoryListQuery.spacesForWindow)
      case ["window", "list", "--display"]: selectorID(selector.last)
        .map(ServiceIPC.InventoryListQuery.windowsOnDisplay)
      case ["window", "list", "--space"]: selectorID(selector.last).map(ServiceIPC.InventoryListQuery.windowsOnSpace)
      default: nil
      }
    }
    guard let query, query.isValid(fields: fields) else { invalidUsage() }

    run(
      json: options.count == 2,
      request: { try ServiceIPC.projectInventory(query, fields: fields, at: $0) }
    ) { response in
      for row in response.inventoryProjection?.rows ?? [] {
        print(fields.map { jsonString(row[$0] ?? .null) }.joined(separator: "\t"))
      }
    }
  }

  private static func getWindowDetails(_ arguments: ArraySlice<String>) {
    let options = arguments.dropFirst(2)
    guard let id: UInt32 = selectorID(arguments.first),
          options.count == 1 || (options.count == 2 && options.last == "--json"),
          let names = options.first?.split(separator: ",", omittingEmptySubsequences: false) else { invalidUsage() }

    let fields = names.compactMap { ServiceIPC.WindowField(rawValue: String($0)) }
    guard !fields.isEmpty, fields.count == names.count, Set(fields).count == fields.count else { invalidUsage() }

    run(json: options.count == 2, request: { try ServiceIPC.windowDetails(id, fields: fields, at: $0) }) { response in
      guard let details = response.windowDetails else { return }

      for field in fields {
        if let value = details.fields[field.rawValue] {
          print("\(field.rawValue)\t\(jsonString(value))")
        }
      }
    }
  }

  private static func selectorID<ID: FixedWidthInteger & UnsignedInteger>(_ operand: String?) -> ID? {
    guard let operand, operand.utf8.allSatisfy({ (48 ... 57).contains($0) }),
          let id = ID(operand), id > 0 else { return nil }

    return id
  }

  private static func runQuery<ID: FixedWidthInteger & UnsignedInteger>(
    _ arguments: ArraySlice<String>,
    request: (ID, ServiceIPC.Endpoint) throws -> ServiceIPC.Response,
    atIndex: ((UInt32, ServiceIPC.Endpoint) throws -> ServiceIPC.Response)? = nil,
    ordered: ((ServiceIPC.OrderedSelector, ServiceIPC.Endpoint) throws -> ServiceIPC.Response)? = nil,
    position: ((ServiceIPC.DisplayPosition, ServiceIPC.Endpoint) throws -> ServiceIPC.Response)? = nil,
    printText: (ServiceIPC.Response) -> Void,
  ) {
    guard arguments.count == 1 || (arguments.count == 2 && arguments.last == "--json"),
          let operand = arguments.first else { invalidUsage() }

    let json = arguments.count == 2
    let indexPrefix = "index:"
    if let ordered, let selector = ServiceIPC.OrderedSelector(rawValue: operand) {
      run(json: json, request: { try ordered(selector, $0) }, printText: printText)
    } else if let position, let selector = ServiceIPC.DisplayPosition(rawValue: operand) {
      run(json: json, request: { try position(selector, $0) }, printText: printText)
    } else if let atIndex, operand.hasPrefix(indexPrefix) {
      guard let index: UInt32 = selectorID(String(operand.dropFirst(indexPrefix.count))) else { invalidUsage() }

      run(json: json, request: { try atIndex(index, $0) }, printText: printText)
    } else {
      guard let id: ID = selectorID(operand) else { invalidUsage() }

      run(json: json, request: { try request(id, $0) }, printText: printText)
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
    // Keep the legacy `--json --json` spelling; otherwise require `--` for literal run options.
    if takesLiteralText, !explicitText, let first = options.first, RunOptions.isFlag(first),
       !options.elementsEqual(["--json", "--json"]) {
      invalidUsage()
    }
    let suffixStart = options.dropFirst(takesLiteralText ? 1 : 0).firstIndex(where: RunOptions.isFlag)
      ?? options.endIndex
    let runOptions = RunOptions(options[suffixStart...])
    options = options[..<suffixStart]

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

    run(json: runOptions.json, submittedRunID: runOptions.requestID, request: {
      try ServiceIPC.runCommand(
        id, argument: argument, applicationBundleID: applicationBundleID, includeOutput: includeOutput,
        detach: runOptions.detach, requestID: runOptions.requestID, requireTracking: runOptions.hasExplicitRunID,
        at: $0,
      )
    }) { response in
      if runOptions.detach {
        printRun(response)
      } else if let output = response.commandOutput {
        FileHandle.standardOutput.write(Data(output.utf8))
      }
    }
  }

  private static func runWorkflow(_ arguments: ArraySlice<String>) {
    guard let id = arguments.first, !id.isEmpty, !id.hasPrefix("-") else { invalidUsage() }

    let options = RunOptions(arguments.dropFirst())
    run(json: options.json, submittedRunID: options.requestID, request: {
      try ServiceIPC.runWorkflow(
        id, detach: options.detach, requestID: options.requestID, requireTracking: options.hasExplicitRunID, at: $0,
      )
    }) { response in
      if options.detach { printRun(response) }
    }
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

  private static func manageRun(_ arguments: ArraySlice<String>, cancel: Bool) {
    guard let id = arguments.first.flatMap(UUID.init(uuidString:)),
          arguments.count == 1 || (arguments.count == 2 && arguments.last == "--json") else { invalidUsage() }

    run(json: arguments.count == 2, cancellationTarget: cancel ? id : nil, request: {
      if cancel { return try ServiceIPC.cancelRun(id, at: $0) }
      return try ServiceIPC.runStatus(id, at: $0)
    }, printText: printRun)
  }

  private static func invalidUsage() -> Never {
    write(usage, to: .standardError)
    exit(2)
  }

  private static func run(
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

  private static func jsonString(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
      return String(decoding: try encoder.encode(value), as: UTF8.self)
    } catch {
      write(ServiceIPC.Failure.invalidResponse.localizedDescription, to: .standardError)
      exit(4)
    }
  }

  private static func printRun(_ response: ServiceIPC.Response) {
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

  private static func printWindows(_ response: ServiceIPC.Response) {
    for window in response.windowList?.windows ?? [] {
      print("\(window.id)\t\(window.pid)\t\(window.app)")
    }
  }

  private static func printDisplays(_ response: ServiceIPC.Response) {
    for display in response.displayList?.displays ?? [] {
      let frame = display.frame
      let columns = [
        String(display.id), display.uuid?.uuidString ?? "",
        String(frame.x), String(frame.y), String(frame.width), String(frame.height),
      ]
      print(columns.joined(separator: "\t"))
    }
  }

  private static func printSpaces(_ response: ServiceIPC.Response) {
    for group in response.spaceList?.groups ?? [] {
      let displayColumns = [
        group.displayIdentifier, group.displayID.map { String($0) } ?? "",
        group.displayUUID?.uuidString ?? "", group.currentSpaceID.map { String($0) } ?? "",
      ]
      for space in group.spaces {
        let spaceColumns = [
          String(space.id), space.uuid?.uuidString ?? "", space.type.map { String($0) } ?? "",
          space.desktopNumber.map { String($0) } ?? "", space.isFullscreen.map { String($0) } ?? "",
          space.isVisible.map { String($0) } ?? "",
        ]
        print((displayColumns + spaceColumns).joined(separator: "\t"))
      }
    }
  }

  private static func write(_ message: String, to stream: FileHandle) {
    stream.write(Data((message + "\n").utf8))
  }
}
