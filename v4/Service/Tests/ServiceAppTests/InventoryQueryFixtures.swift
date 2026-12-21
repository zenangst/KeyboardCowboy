import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
@testable import Spaces
import Testing

func spaceGroup(displayID: UInt32, spaceIDs: [UInt64], currentSpaceID: UInt64? = nil) -> Spaces.SpaceGroup {
  .init(displayIdentifier: "display-\(displayID)", displayID: displayID, displayUUID: nil, spaces: spaceIDs.map { id in
    .init(
      id: id,
      uuid: nil,
      type: 0,
      desktopNumber: nil,
      isFullscreen: false,
      isVisible: currentSpaceID.map { $0 == id },
    )
  }, currentSpaceID: currentSpaceID)
}

func spaceInventory(displays: [UInt32], groups: [Spaces.SpaceGroup]?) -> Spaces.Inventory {
  .init(displays: displays.map { .init(id: $0, uuid: nil, frame: .zero) }, spaceGroups: groups)
}

@MainActor
func relationshipSources(spaceIDs: [UInt64]?) -> WindowDetailsQuery.Sources {
  .init(nativeRows: { id in
    #expect(id == 31)
    return [[kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: 42]]
  }, application: { _, _ in
    Issue.record("A membership query must not read application metadata")
    return nil
  }, isAccessibilityTrusted: {
    Issue.record("A membership query must not check AX trust")
    return false
  }, accessibilityValues: { _, _, _, _, _ in
    Issue.record("A membership query must not read AX values")
    return nil
  }, spaceIDs: { id in
    #expect(id == 31)
    return spaceIDs
  })
}

func windowRow(_ id: UInt32, onScreen: Bool, spaceIDs: [UInt64]?) -> ServiceIPC.WindowList.Row {
  .init(
    id: id,
    pid: 42,
    app: "Example",
    bundleID: nil,
    layer: 0,
    isOnScreen: onScreen,
    frame: .init(x: 0, y: 0, width: 100, height: 100),
    spaceIDs: spaceIDs,
  )
}
