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
