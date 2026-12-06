import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
@testable import Spaces
import Testing

@Test func inventoryQueryDistinguishesEmptyAndUnavailableResults() throws {
  #expect(throws: ServiceIPC.Failure.displayQueryFailed) { try InventoryQuery.displays(nil) }
  #expect(throws: ServiceIPC.Failure.spaceQueryUnavailable) { try InventoryQuery.spaces(nil) }
  #expect(try InventoryQuery.displays([]).displays.isEmpty)
  #expect(try InventoryQuery.spaces([]).groups.isEmpty)
}

@Test func inventoryQueryPreservesDisplayOrderAndGlobalFrames() throws {
  let uuid = UUID()
  let result = try InventoryQuery.displays([
    .init(id: 30, uuid: uuid, frame: CGRect(x: -1440, y: -200, width: 1440, height: 900)),
    .init(id: 12, uuid: nil, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
  ])

  #expect(result.displays == [
    .init(id: 30, uuid: uuid, frame: .init(x: -1440, y: -200, width: 1440, height: 900)),
    .init(id: 12, uuid: nil, frame: .init(x: 0, y: 0, width: 1920, height: 1080)),
  ])
}

@Test func inventoryQueryPreservesSpaceGroupOrderAndProviderMembership() throws {
  let displayUUID = UUID()
  let spaceUUID = UUID()
  let identifier = displayUUID.uuidString.lowercased()
  let emptyGroupIdentifier = UUID().uuidString
  let result = try InventoryQuery.spaces([
    .init(displayIdentifier: identifier, displayID: 30, displayUUID: displayUUID, spaces: [
      .init(id: 52, uuid: nil, type: 0, desktopNumber: 1, isFullscreen: false, isVisible: false),
      .init(id: 9, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true),
    ], currentSpaceID: 9),
    .init(displayIdentifier: "Main", displayID: nil, displayUUID: nil, spaces: [
      .init(id: 11, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil),
    ], currentSpaceID: nil),
    .init(displayIdentifier: emptyGroupIdentifier, displayID: nil, displayUUID: nil, spaces: [], currentSpaceID: nil),
  ])

  #expect(result.groups.map(\.displayIdentifier) == [identifier, "Main", emptyGroupIdentifier])
  #expect(result.groups.map(\.displayID) == [30, nil, nil])
  #expect(result.groups.map(\.displayUUID) == [displayUUID, nil, nil])
  #expect(result.groups.map(\.currentSpaceID) == [9, nil, nil])
  #expect(result.groups.map(\.spaces) == [
    [
      .init(id: 52, uuid: nil, type: 0, desktopNumber: 1, isFullscreen: false, isVisible: false),
      .init(id: 9, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true),
    ],
    [.init(id: 11, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil)],
    [],
  ])
}

@Test func displaySelectorUsesOnlineDisplayInventory() throws {
  let displays: [Spaces.Display] = [
    .init(id: 30, uuid: nil, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900)),
    .init(id: 12, uuid: nil, frame: .zero),
  ]

  let match = try InventoryQuery.display(30, in: displays)
  #expect(match.displays == [
    .init(id: 30, uuid: nil, frame: .init(x: -1440, y: 0, width: 1440, height: 900)),
  ])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) { try InventoryQuery.display(31, in: displays) }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try InventoryQuery.display(30, in: displays + displays)
  }
  #expect(throws: ServiceIPC.Failure.displayQueryFailed) { try InventoryQuery.display(30, in: nil) }
}

@Test func spaceSelectorsRetainGroupMetadataAndDistinguishKnownEmpty() throws {
  let group = spaceGroup(displayID: 30, spaceIDs: [52, 53], currentSpaceID: 53)
  let empty = spaceGroup(displayID: 12, spaceIDs: [])
  let inventory = spaceInventory(displays: [30, 12], groups: [group, empty])

  let all = try InventoryQuery.spaces(inventory.spaceGroups)
  let selected = try InventoryQuery.spaces(.id(52), in: inventory)
  #expect(selected.groups == [
    .init(displayIdentifier: group.displayIdentifier, displayID: 30, displayUUID: nil, currentSpaceID: 53,
          spaces: [all.groups[0].spaces[0]]),
  ])
  #expect(try InventoryQuery.spaces(.display(30), in: inventory).groups == [all.groups[0]])
  #expect(try InventoryQuery.spaces(.display(12), in: inventory).groups == [all.groups[1]])
}

@Test func spaceSelectorsDistinguishUnknownTargetsFromUnverifiedMembership() {
  let first = spaceGroup(displayID: 30, spaceIDs: [52])
  let second = spaceGroup(displayID: 12, spaceIDs: [52])
  let inventory = spaceInventory(displays: [30, 12, 51], groups: [first, second])

  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) { try InventoryQuery.spaces(.id(99), in: inventory) }
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) { try InventoryQuery.spaces(.display(99), in: inventory) }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) { try InventoryQuery.spaces(.id(52), in: inventory) }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try InventoryQuery.spaces(.display(51), in: inventory)
  }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try InventoryQuery.spaces(.display(30), in: spaceInventory(displays: [30], groups: [first, first]))
  }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try InventoryQuery.spaces(.id(52), in: spaceInventory(displays: [30], groups: nil))
  }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try WindowQuery.membershipTarget(for: .display(30), in: inventory)
  }
}

@Test func windowSelectorsUseReportedMembershipAndPreserveInventoryOrderAndFocus() throws {
  let topology = spaceInventory(displays: [30, 12], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52, 53, 54]),
    spaceGroup(displayID: 12, spaceIDs: [62]),
  ])
  let offScreen = windowRow(33, onScreen: false, spaceIDs: [53, 62])
  let focused = windowRow(31, onScreen: true, spaceIDs: [52])
  let unassigned = windowRow(34, onScreen: true, spaceIDs: [])
  let inventory = ServiceIPC.WindowList(windows: [offScreen, focused, unassigned], focusedWindowID: 31)

  #expect(try WindowQuery.window(33, in: inventory) == .init(windows: [offScreen], focusedWindowID: nil))
  #expect(try WindowQuery.window(31, in: inventory) == .init(windows: [focused], focusedWindowID: 31))
  let displaySpaces = try WindowQuery.membershipTarget(for: .display(30), in: topology).spaceIDs
  #expect(try WindowQuery.windows(in: inventory, matching: displaySpaces) ==
    .init(windows: [offScreen, focused], focusedWindowID: 31))
  let secondDisplaySpaces = try WindowQuery.membershipTarget(for: .display(12), in: topology).spaceIDs
  #expect(try WindowQuery.windows(in: inventory, matching: secondDisplaySpaces) ==
    .init(windows: [offScreen], focusedWindowID: nil))
  let space = try WindowQuery.membershipTarget(for: .id(53), in: topology).spaceIDs
  #expect(try WindowQuery.windows(in: inventory, matching: space) ==
    .init(windows: [offScreen], focusedWindowID: nil))
  let emptySpace = try WindowQuery.membershipTarget(for: .id(54), in: topology).spaceIDs
  #expect(try WindowQuery.windows(in: inventory, matching: emptySpace) ==
    .init(windows: [], focusedWindowID: nil))
}

@Test func windowSelectorsDistinguishUnknownIDsFromUnverifiedMembership() throws {
  let assigned = windowRow(31, onScreen: true, spaceIDs: [52])
  let unknown = windowRow(32, onScreen: false, spaceIDs: nil)
  let inventory = ServiceIPC.WindowList(windows: [assigned, unknown], focusedWindowID: 31)
  #expect(try WindowQuery.window(32, in: inventory) == .init(windows: [unknown], focusedWindowID: nil))
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) { try WindowQuery.window(99, in: inventory) }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try WindowQuery.window(31, in: .init(windows: [assigned, assigned], focusedWindowID: nil))
  }
  #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try WindowQuery.windows(in: inventory, matching: [52])
  }
}

@Test func emptyDisplayGroupDoesNotDependOnUnrelatedWindowMembership() throws {
  let topology = spaceInventory(displays: [30], groups: [spaceGroup(displayID: 30, spaceIDs: [])])
  let target = try WindowQuery.membershipTarget(for: .display(30), in: topology)
  let unknown = windowRow(31, onScreen: true, spaceIDs: nil)
  #expect(try WindowQuery.windows(in: .init(windows: [unknown], focusedWindowID: 31), matching: target.spaceIDs) ==
    .init(windows: [], focusedWindowID: nil))
}

@Test func windowMembershipTargetIgnoresPresentationChangesButDetectsOwnershipChanges() throws {
  let before = spaceInventory(displays: [30, 12], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52, 53], currentSpaceID: 52),
    spaceGroup(displayID: 12, spaceIDs: [61]),
  ])
  let reordered = spaceInventory(displays: [30, 12], groups: [
    spaceGroup(displayID: 12, spaceIDs: [61, 62]),
    spaceGroup(displayID: 30, spaceIDs: [53, 52], currentSpaceID: 53),
  ])
  let moved = spaceInventory(displays: [30, 12], groups: [
    spaceGroup(displayID: 30, spaceIDs: [53]),
    spaceGroup(displayID: 12, spaceIDs: [52, 61]),
  ])
  let target = try WindowQuery.membershipTarget(for: .id(52), in: before)
  #expect(try WindowQuery.membershipTarget(for: .id(52), in: reordered) == target)
  #expect(try WindowQuery.membershipTarget(for: .id(52), in: moved) != target)
}

private func spaceGroup(displayID: UInt32, spaceIDs: [UInt64], currentSpaceID: UInt64? = nil) -> Spaces.SpaceGroup {
  .init(displayIdentifier: "display-\(displayID)", displayID: displayID, displayUUID: nil, spaces: spaceIDs.map { id in
    .init(id: id, uuid: nil, type: 0, desktopNumber: nil, isFullscreen: false,
          isVisible: currentSpaceID.map { $0 == id })
  }, currentSpaceID: currentSpaceID)
}

private func spaceInventory(displays: [UInt32], groups: [Spaces.SpaceGroup]?) -> Spaces.Inventory {
  .init(displays: displays.map { .init(id: $0, uuid: nil, frame: .zero) }, spaceGroups: groups)
}

private func windowRow(_ id: UInt32, onScreen: Bool, spaceIDs: [UInt64]?) -> ServiceIPC.WindowList.Row {
  .init(id: id, pid: 42, app: "Example", bundleID: nil, layer: 0, isOnScreen: onScreen,
        frame: .init(x: 0, y: 0, width: 100, height: 100), spaceIDs: spaceIDs)
}
