import Foundation
@testable import Spaces
import Testing

private let firstDisplay = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xAB))
private let secondDisplay = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xCD))

@Test func inventoryDecodesEachDisplaysOrderedSpacesAndVisibility() throws {
  let spaceUUID = "62F88932-A3CE-43FE-AE80-B1559768B246"
  let rows: [[String: Any]] = [
    ["Display Identifier": firstDisplay.uuidString.lowercased(),
     "Current Space": ["ManagedSpaceID": UInt64.max],
     "Spaces": [
      ["id64": 42, "ManagedSpaceID": 42, "type": 0, "uuid": spaceUUID],
      ["id64": UInt64.max, "type": 4, "uuid": ""],
      ["id64": 5, "type": 0],
     ]],
    ["Display Identifier": secondDisplay.uuidString,
     "Current Space": ["id64": 200],
     "Spaces": [["ManagedSpaceID": 200, "type": 0], ["id64": 100, "type": 8]]],
  ]
  let displays = [
    Spaces.Display(id: 11, uuid: secondDisplay, frame: .zero),
    Spaces.Display(id: 33, uuid: firstDisplay, frame: .zero),
  ]
  let groups = try #require(Spaces.decodeSpaceGroups(rows, displays: displays))
  #expect(groups.map(\.displayIdentifier) == [firstDisplay.uuidString.lowercased(), secondDisplay.uuidString])
  #expect(groups.map(\.displayID) == [33, 11])
  #expect(groups.map(\.displayUUID) == [firstDisplay, secondDisplay])
  #expect(groups.map(\.currentSpaceID) == [UInt64.max, 200])
  #expect(groups.map { $0.spaces.map(\.id) } == [[42, UInt64.max, 5], [200, 100]])
  #expect(groups.map { $0.spaces.map(\.isVisible) } == [[false, true, false], [true, false]])
  #expect(groups.map { $0.spaces.map(\.desktopNumber) } == [[1, nil, 2], [1, nil]])
  #expect(groups.map { $0.spaces.map(\.isFullscreen) } == [[false, true, false], [false, nil]])
  #expect(groups[1].spaces.map(\.type) == [0, 8])
  #expect(groups[0].spaces.map(\.uuid) == [UUID(uuidString: spaceUUID), nil, nil])
  #expect(Spaces.Inventory(displays: displays, spaceGroups: groups).focusedSpaceID == nil)
}

@Test func inventoryPreservesEmptySpaceListsAndUnmatchedDisplayGroups() throws {
  #expect(Spaces.decodeSpaceGroups(nil, displays: nil) == nil)
  #expect(Spaces.decodeSpaceGroups([], displays: nil)?.isEmpty == true)

  let displays = [
    Spaces.Display(id: 11, uuid: firstDisplay, frame: .zero),
    Spaces.Display(id: 33, uuid: secondDisplay, frame: .zero),
  ]
  let main: [[String: Any]] = [["Display Identifier": "Main", "Spaces": []]]
  let shared = try #require(Spaces.decodeSpaceGroups(main, displays: displays)?.first)
  #expect(shared.spaces.isEmpty)
  #expect(shared.currentSpaceID == nil)
  #expect(shared.displayID == nil)
  #expect(shared.displayUUID == nil)
  let single = try #require(Spaces.decodeSpaceGroups(main, displays: [displays[0]])?.first)
  #expect(single.displayID == 11)
  #expect(single.displayUUID == firstDisplay)

  let unmatched = try #require(Spaces.decodeSpaceGroups([
    ["Display Identifier": secondDisplay.uuidString,
     "Current Space": ["id64": 500],
     "Spaces": [["id64": 1], ["id64": 2, "type": 0]]],
  ], displays: [displays[0]])?.first)
  #expect(unmatched.displayUUID == secondDisplay)
  #expect(unmatched.displayID == nil)
  #expect(unmatched.currentSpaceID == nil)
  #expect(unmatched.spaces.map(\.isVisible) == [nil, nil])
  #expect(unmatched.spaces.map(\.desktopNumber) == [nil, nil])
}

@Test func inventoryRejectsMalformedOrDuplicateMembership() {
  func rows(_ spaces: [[String: Any]], display: String = firstDisplay.uuidString) -> [[String: Any]] {
    [["Display Identifier": display, "Spaces": spaces]]
  }
  let invalidIDs: [Any] = [0, -1, 1.5, true, "21", NSNull(), NSDecimalNumber(string: "18446744073709551616")]
  for invalid in invalidIDs {
    #expect(Spaces.decodeSpaceGroups(rows([["id64": invalid]]), displays: nil) == nil)
  }
  #expect(Spaces.decodeSpaceGroups(rows([["id64": 1, "ManagedSpaceID": 2]]), displays: nil) == nil)
  #expect(Spaces.decodeSpaceGroups(rows([["id64": 1], ["ManagedSpaceID": 1]]), displays: nil) == nil)
  #expect(Spaces.decodeSpaceGroups(rows([], display: "invalid"), displays: nil) == nil)
  #expect(Spaces.decodeSpaceGroups([["Display Identifier": "Main"]], displays: nil) == nil)
  #expect(Spaces.decodeSpaceGroups(rows([]) + rows([], display: firstDisplay.uuidString.lowercased()),
                                  displays: nil) == nil)
}
