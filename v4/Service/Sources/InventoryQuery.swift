import ServiceIPC
import Spaces

enum InventoryQuery {
  static func displays(_ displays: [Spaces.Display]?) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard let displays else { throw .displayQueryFailed }

    return .init(displays: displays.map { display in
      let frame = display.frame
      return .init(id: display.id, uuid: display.uuid, frame: .init(
        x: frame.origin.x, y: frame.origin.y, width: frame.size.width, height: frame.size.height,
      ))
    })
  }

  static func spaces(_ groups: [Spaces.SpaceGroup]?) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    guard let groups else { throw .spaceQueryUnavailable }

    return .init(groups: groups.map { group in project(group, spaces: group.spaces) })
  }

  static func display(
    _ id: UInt32, in displays: [Spaces.Display]?,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard let displays else { throw .displayQueryFailed }

    let matches = displays.filter { $0.id == id }
    guard !matches.isEmpty else { throw .queryTargetNotFound }
    guard matches.count == 1 else { throw .queryMembershipUnavailable }

    return try self.displays(matches)
  }

  static func spaces(
    _ selector: ServiceIPC.SpaceSelector, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    switch selector {
    case .id(let id):
      guard let groups = inventory.spaceGroups else { throw .queryMembershipUnavailable }

      let matches = groups.flatMap { group in
        group.spaces.filter { $0.id == id }.map { (group, $0) }
      }
      guard let (group, space) = matches.first else { throw .queryTargetNotFound }
      guard matches.count == 1 else { throw .queryMembershipUnavailable }

      return .init(groups: [project(group, spaces: [space])])
    case .display(let id):
      guard let displays = inventory.displays else { throw .queryMembershipUnavailable }

      let online = displays.filter { $0.id == id }
      guard !online.isEmpty else { throw .queryTargetNotFound }
      guard online.count == 1, let groups = inventory.spaceGroups else { throw .queryMembershipUnavailable }

      let matches = groups.filter { $0.displayID == id }
      guard let group = matches.first, matches.count == 1 else { throw .queryMembershipUnavailable }

      return .init(groups: [project(group, spaces: group.spaces)])
    }
  }

  private static func project(_ group: Spaces.SpaceGroup, spaces: [Spaces.Space]) -> ServiceIPC.SpaceList.Group {
    .init(
      displayIdentifier: group.displayIdentifier, displayID: group.displayID, displayUUID: group.displayUUID,
      currentSpaceID: group.currentSpaceID, spaces: spaces.map { space in
        .init(
          id: space.id, uuid: space.uuid, type: space.type, desktopNumber: space.desktopNumber,
          isFullscreen: space.isFullscreen, isVisible: space.isVisible,
        )
      },
    )
  }
}
