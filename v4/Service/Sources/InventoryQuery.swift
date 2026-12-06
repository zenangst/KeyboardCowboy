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

    return .init(groups: groups.map { group in
      .init(
        displayIdentifier: group.displayIdentifier, displayID: group.displayID, displayUUID: group.displayUUID,
        currentSpaceID: group.currentSpaceID, spaces: group.spaces.map { space in
          .init(
            id: space.id, uuid: space.uuid, type: space.type, desktopNumber: space.desktopNumber,
            isFullscreen: space.isFullscreen, isVisible: space.isVisible,
          )
        },
      )
    })
  }
}
