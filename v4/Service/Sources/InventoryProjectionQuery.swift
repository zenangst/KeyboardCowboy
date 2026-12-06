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
    windowSources: WindowQuery.Sources = .live, windowDetailsSources: WindowDetailsQuery.Sources = .live,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.InventoryProjection {
    switch query {
    case .displays:
      return try project(InventoryQuery.displays(onlineDisplays()), fields: fields)
    case .displaysOnSpace(let id):
      return try await project(InventoryQuery.displayOwner(.space(id), inventory: inventory), fields: fields)
    case .displaysOnWindow(let id):
      return try await project(
        InventoryQuery.displayOwner(.window(id), using: windowDetailsSources, inventory: inventory), fields: fields,
      )
    case .spaces:
      return try project(InventoryQuery.spaces(inventory().spaceGroups), fields: fields)
    case .spacesOnDisplay(let id):
      return try project(InventoryQuery.spaces(.display(id), in: inventory()), fields: fields)
    case .spacesForWindow(let id):
      return try await project(
        InventoryQuery.spaces(forWindow: id, using: windowDetailsSources, inventory: inventory), fields: fields,
      )
    case .windows(let all):
      return try await project(
        WindowQuery.list(all ? .all : .visible, includeFocus: false, using: windowSources), fields: fields,
      )
    case .windowsOnDisplay(let id):
      return try await project(
        WindowQuery.windows(on: .display(id), includeFocus: false, inventory: inventory, using: windowSources),
        fields: fields,
      )
    case .windowsOnSpace(let id):
      return try await project(
        WindowQuery.windows(on: .id(id), includeFocus: false, inventory: inventory, using: windowSources),
        fields: fields,
      )
    }
  }

  private static func project(_ list: ServiceIPC.DisplayList, fields: [String]) -> ServiceIPC.InventoryProjection {
    .init(rows: list.displays.map { display in
      row(fields) { field in
        switch field {
        case "id": .integer(Int64(display.id))
        case "uuid": display.uuid.map { .string($0.uuidString) } ?? .null
        case "frame": .frame(display.frame)
        default: .null
        }
      }
    })
  }

  private static func project(_ list: ServiceIPC.SpaceList, fields: [String]) -> ServiceIPC.InventoryProjection {
    .init(rows: list.groups.flatMap { group in
      group.spaces.map { space in
        row(fields) { field in
          switch field {
          case "id": .unsigned(space.id)
          case "uuid": space.uuid.map { .string($0.uuidString) } ?? .null
          case "type": space.type.map(Value.unsigned) ?? .null
          case "desktopNumber": space.desktopNumber.map { .integer(Int64($0)) } ?? .null
          case "isFullscreen": space.isFullscreen.map(Value.bool) ?? .null
          case "isVisible": space.isVisible.map(Value.bool) ?? .null
          case "displayIdentifier": .string(group.displayIdentifier)
          case "displayID": group.displayID.map { .integer(Int64($0)) } ?? .null
          case "displayUUID": group.displayUUID.map { .string($0.uuidString) } ?? .null
          case "currentSpaceID": group.currentSpaceID.map(Value.unsigned) ?? .null
          default: .null
          }
        }
      }
    })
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
