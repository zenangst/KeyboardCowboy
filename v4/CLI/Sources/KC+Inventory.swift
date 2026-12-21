import Darwin
import Foundation
import ServiceIPC

extension KeyboardCowboyCLI {
  static func inventory(_ arguments: [String]) {
    if arguments.dropFirst().first == "list", arguments.contains("--fields") {
      projectInventory(arguments)
      return
    }
    switch arguments.first {
    case "window": windowQuery(arguments)
    case "display": displayQuery(arguments)
    case "space": spaceQuery(arguments)
    default: invalidUsage()
    }
  }

  private static func windowQuery(_ arguments: [String]) {
    switch arguments {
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
    default: invalidUsage()
    }
  }

  private static func displayQuery(_ arguments: [String]) {
    switch arguments {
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
    default: invalidUsage()
    }
  }

  private static func spaceQuery(_ arguments: [String]) {
    switch arguments {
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
    default: invalidUsage()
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
    let query = inventoryQuery(selector)
    guard let query, query.isValid(fields: fields) else { invalidUsage() }

    run(
      json: options.count == 2,
      request: { try ServiceIPC.projectInventory(query, fields: fields, at: $0) },
      printText: { response in
        for row in response.inventoryProjection?.rows ?? [] {
          print(fields.map { jsonString(row[$0] ?? .null) }.joined(separator: "\t"))
        }
      },
    )
  }

  private static func inventoryQuery(_ selector: ArraySlice<String>) -> ServiceIPC.InventoryListQuery? {
    switch Array(selector) {
    case ["display", "list"]: .displays
    case ["space", "list"]: .spaces
    case ["window", "list"]: .windows(all: false)
    case ["window", "list", "--all"]: .windows(all: true)
    default:
      filteredInventoryQuery(selector)
    }
  }

  private static func filteredInventoryQuery(_ selector: ArraySlice<String>) -> ServiceIPC.InventoryListQuery? {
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

  private static func getWindowDetails(_ arguments: ArraySlice<String>) {
    let options = arguments.dropFirst(2)
    guard let id: UInt32 = selectorID(arguments.first),
          options.count == 1 || (options.count == 2 && options.last == "--json"),
          let names = options.first?.split(separator: ",", omittingEmptySubsequences: false) else { invalidUsage() }

    let fields = names.compactMap { ServiceIPC.WindowField(rawValue: String($0)) }
    guard !fields.isEmpty, fields.count == names.count, Set(fields).count == fields.count else { invalidUsage() }

    run(
      json: options.count == 2,
      request: { try ServiceIPC.windowDetails(id, fields: fields, at: $0) },
      printText: { response in
        guard let details = response.windowDetails else { return }

        for field in fields {
          if let value = details.fields[field.rawValue] {
            print("\(field.rawValue)\t\(jsonString(value))")
          }
        }
      },
    )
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
}
