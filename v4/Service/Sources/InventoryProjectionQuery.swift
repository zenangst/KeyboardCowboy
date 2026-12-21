import Foundation
import ServiceIPC
import Spaces

enum InventoryProjectionQuery {
  private typealias Value = ServiceIPC.WindowDetails.Value

  @MainActor
  static func project(
    _ query: ServiceIPC.InventoryListQuery, fields: [String],
    onlineDisplays: @MainActor () -> [Spaces.Display]? = Spaces.onlineDisplays,
    inventory: @MainActor () -> Spaces.Inventory = Spaces.inventory,
    orderedInventory: @MainActor () -> Spaces.OrderedInventory = Spaces.orderedInventory,
    currentInventory: @MainActor () -> Spaces.CurrentInventory = Spaces.currentInventory,
    relativeInventory: @MainActor () -> Spaces.RelativeInventory = Spaces.relativeInventory,
    windowSources: WindowQuery.Sources = .live, windowDetailsSources: WindowDetailsQuery.Sources = .live,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.InventoryProjection {
    let wantsIndex = fields.contains("index")
    let wantsFocus = fields.contains("hasFocus")
    let wantsDisplaySpaceIDs = fields.contains("spaceIDs")
    var state = Selection(wantsIndex: wantsIndex, wantsFocus: wantsFocus)
    // Keep window membership reads on either side of the inventory snapshot.
    func readInventory() -> Spaces.Inventory {
      state.read(inventory, orderedInventory, currentInventory, relativeInventory)
    }
    var displayTopology: Spaces.Inventory?
    func readDisplayInventory() -> Spaces.Inventory {
      let snapshot = readInventory()
      if wantsDisplaySpaceIDs { displayTopology = snapshot }
      return snapshot
    }

    let list: ServiceIPC.DisplayList
    switch query {
    case .displays:
      let needsTopology = wantsIndex || wantsFocus || wantsDisplaySpaceIDs
      list = try InventoryQuery.displays(needsTopology ? readDisplayInventory().displays : onlineDisplays())
    case let .displaysOnSpace(id):
      list = try await InventoryQuery.displayOwner(.space(id), inventory: readDisplayInventory)
    case let .displaysOnWindow(id):
      list = try await InventoryQuery.displayOwner(
        .window(id), using: windowDetailsSources, inventory: readDisplayInventory,
      )
    case .spaces:
      let list = try InventoryQuery.spaces(readInventory().spaceGroups)
      return project(list, fields: fields, ordered: state.ordered, focusedID: state.spaceID)
    case let .spacesOnDisplay(id):
      let list = try InventoryQuery.spaces(.display(id), in: readInventory())
      return project(list, fields: fields, ordered: state.ordered, focusedID: state.spaceID)
    case let .spacesForWindow(id):
      let list = try await InventoryQuery.spaces(forWindow: id, using: windowDetailsSources, inventory: readInventory)
      return project(list, fields: fields, ordered: state.ordered, focusedID: state.spaceID)
    case let .windows(all):
      return try await project(
        WindowQuery.list(all ? .all : .visible, includeFocus: false, using: windowSources), fields: fields,
      )
    case let .windowsOnDisplay(id):
      return try await project(
        WindowQuery.windows(on: .display(id), includeFocus: false, inventory: inventory, using: windowSources),
        fields: fields,
      )
    case let .windowsOnSpace(id):
      return try await project(
        WindowQuery.windows(on: .id(id), includeFocus: false, inventory: inventory, using: windowSources),
        fields: fields,
      )
    }
    return project(list, fields: fields, ordered: state.ordered, focusedID: state.displayID, topology: displayTopology)
  }

  @MainActor private struct Selection {
    let wantsIndex: Bool
    let wantsFocus: Bool
    var ordered: Spaces.OrderedInventory?
    var focused: Spaces.Inventory?
    var displayID: UInt32?
    var spaceID: UInt64?

    mutating func read(
      _ inventory: () -> Spaces.Inventory, _ orderedInventory: () -> Spaces.OrderedInventory,
      _ currentInventory: () -> Spaces.CurrentInventory, _ relativeInventory: () -> Spaces.RelativeInventory,
    ) -> Spaces.Inventory {
      if let focused { return focused }
      if wantsFocus, wantsIndex {
        let snapshot = relativeInventory()
        ordered = snapshot.ordered
        focused = snapshot.ordered.inventory
        displayID = snapshot.displayID
        spaceID = snapshot.spaceID
        return snapshot.ordered.inventory
      }
      if wantsFocus {
        let snapshot = currentInventory()
        focused = snapshot.inventory
        displayID = snapshot.displayID
        spaceID = snapshot.spaceID
        return snapshot.inventory
      }
      guard wantsIndex else { return inventory() }

      let snapshot = ordered ?? orderedInventory()
      ordered = snapshot
      return snapshot.inventory
    }
  }

  private static func project(
    _ list: ServiceIPC.DisplayList, fields: [String], ordered: Spaces.OrderedInventory?, focusedID: UInt32?,
    topology: Spaces.Inventory?,
  ) -> ServiceIPC.InventoryProjection {
    let indices = indexes(ordered.flatMap { try? InventoryQuery.displayOrder(in: $0) })
    return .init(rows: list.displays.map { display in
      row(fields) { field in
        switch field {
        case "id": .integer(Int64(display.id))
        case "index": indices[display.id] ?? .null
        case "hasFocus": focusedID.map { .bool($0 == display.id) } ?? .null
        case "spaceIDs": displaySpaceIDs(for: display, in: topology).map(Value.spaceIDs) ?? .null
        case "uuid": display.uuid.map { .string($0.uuidString) } ?? .null
        case "frame": .frame(display.frame)
        default: .null
        }
      }
    })
  }

  private static func displaySpaceIDs(
    for display: ServiceIPC.DisplayList.Row, in topology: Spaces.Inventory?,
  ) -> [UInt64]? {
    guard topology?.displays?.filter({ $0.id == display.id }).count == 1,
          let groups = topology?.spaceGroups else { return nil }

    let matches = groups.filter { $0.displayID == display.id }
    guard let group = matches.first, matches.count == 1, group.displayUUID == display.uuid else { return nil }

    let ids = group.spaces.map(\.id)
    let uniqueIDs = Set(ids)
    // Each reported Space must belong to only one group in the snapshot.
    let occurrences = groups.lazy.flatMap(\.spaces).filter { uniqueIDs.contains($0.id) }.count
    return occurrences == uniqueIDs.count ? ids : nil
  }

  private static func project(
    _ list: ServiceIPC.SpaceList, fields: [String], ordered: Spaces.OrderedInventory?, focusedID: UInt64?,
  ) -> ServiceIPC.InventoryProjection {
    let indices = indexes(ordered.flatMap { try? InventoryQuery.spaceOrder(in: $0) })
    return .init(rows: list.groups.flatMap { group in
      group.spaces.map { space in
        row(fields) { field in
          switch field {
          case "id": .unsigned(space.id)
          case "index": indices[space.id] ?? .null
          case "hasFocus": focusedID.map { .bool($0 == space.id) } ?? .null
          case "uuid": space.uuid.map { .string($0.uuidString) } ?? .null
          case "type": space.type.map(Value.unsigned) ?? .null
          case "desktopNumber": space.desktopNumber.map { .integer(Int64($0)) } ?? .null
          case "isFullscreen": space.isFullscreen.map(Value.bool) ?? .null
          case "isVisible": space.isVisible.map(Value.bool) ?? .null
          default: groupValue(field, in: group)
          }
        }
      }
    })
  }

  private static func groupValue(_ field: String, in group: ServiceIPC.SpaceList.Group) -> Value {
    switch field {
    case "displayIdentifier": .string(group.displayIdentifier)
    case "displayID": group.displayID.map { .integer(Int64($0)) } ?? .null
    case "displayUUID": group.displayUUID.map { .string($0.uuidString) } ?? .null
    case "currentSpaceID": group.currentSpaceID.map(Value.unsigned) ?? .null
    default: .null
    }
  }

  private static func indexes<ID: Hashable>(_ order: [ID]?) -> [ID: Value] {
    Dictionary(uniqueKeysWithValues: (order ?? []).enumerated().map { ($0.element, .integer(Int64($0.offset) + 1)) })
  }

  private static func project(_ list: ServiceIPC.WindowList, fields: [String]) -> ServiceIPC.InventoryProjection {
    .init(rows: list.windows.map { window in
      row(fields) { field in
        switch field {
        case "id": .integer(Int64(window.id))
        case "pid": .integer(Int64(window.pid))
        case "app": .string(window.app)
        case "bundleID": window.bundleID.map(Value.string) ?? .null
        case "frame": .frame(window.frame)
        case "layer": .integer(Int64(window.layer))
        case "isOnScreen": .bool(window.isOnScreen)
        case "spaceIDs": window.spaceIDs.map(Value.spaceIDs) ?? .null
        default: .null
        }
      }
    })
  }

  private static func row(_ fields: [String], value: (String) -> Value) -> [String: Value] {
    fields.reduce(into: [:]) { row, field in row[field] = value(field) }
  }
}
