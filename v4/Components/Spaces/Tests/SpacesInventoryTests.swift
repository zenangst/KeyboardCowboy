import Foundation
@testable import Spaces
import Testing

private let firstDisplay = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xAB))
private let secondDisplay = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xCD))

@Test func `inventory decodes each displays ordered spaces and visibility`() throws {
  let spaceUUID = "62F88932-A3CE-43FE-AE80-B1559768B246"
  let rows: [[String: Any]] = [
    [
      "Display Identifier": firstDisplay.uuidString.lowercased(),
      "Current Space": ["ManagedSpaceID": UInt64.max],
      "Spaces": [
        ["id64": 42, "ManagedSpaceID": 42, "type": 0, "uuid": spaceUUID],
        ["id64": UInt64.max, "type": 4, "uuid": ""],
        ["id64": 5, "type": 0],
      ],
    ],
    [
      "Display Identifier": secondDisplay.uuidString,
      "Current Space": ["id64": 200],
      "Spaces": [["ManagedSpaceID": 200, "type": 0], ["id64": 100, "type": 8]],
    ],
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

@Test func `inventory preserves empty space lists and unmatched display groups`() throws {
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
    [
      "Display Identifier": secondDisplay.uuidString,
      "Current Space": ["id64": 500],
      "Spaces": [["id64": 1], ["id64": 2, "type": 0]],
    ],
  ], displays: [displays[0]])?.first)
  #expect(unmatched.displayUUID == secondDisplay)
  #expect(unmatched.displayID == nil)
  #expect(unmatched.currentSpaceID == nil)
  #expect(unmatched.spaces.map(\.isVisible) == [nil, nil])
  #expect(unmatched.spaces.map(\.desktopNumber) == [nil, nil])
}

@Test func `inventory rejects malformed or duplicate membership`() {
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
  #expect(Spaces.decodeSpaceGroups(
    rows([]) + rows([], display: firstDisplay.uuidString.lowercased()),
    displays: nil,
  ) == nil)
}

@Test func `current inventory brackets the topology with global signals`() {
  let inventory = currentFixture()
  var calls: [String] = []
  let current = Spaces.currentInventory(
    readDisplayIdentifier: {
      calls.append("display")
      return calls.count == 1 ? secondDisplay.uuidString.lowercased() : secondDisplay.uuidString
    },
    readSpaceID: {
      calls.append("space")
      return 22
    },
    readInventory: {
      calls.append("inventory")
      return inventory
    },
  )

  #expect(calls == ["display", "space", "inventory", "space", "display"])
  #expect(current.displayID == 33)
  #expect(current.spaceID == 22)
  #expect(current.inventory.displays?.map(\.id) == [11, 33])
  #expect(current.inventory.spaceGroups?.map(\.currentSpaceID) == [21, 22])
  #expect(current.inventory.focusedSpaceID == nil)
}

@Test func `current inventory rejects only the signal that changed`() {
  let inventory = currentFixture()
  var displayIdentifiers = [secondDisplay.uuidString, firstDisplay.uuidString].makeIterator()
  let changedDisplay = Spaces.currentInventory(
    readDisplayIdentifier: { displayIdentifiers.next() },
    readSpaceID: { 22 },
    readInventory: { inventory },
  )
  #expect(changedDisplay.displayID == nil)
  #expect(changedDisplay.spaceID == 22)

  var spaceIDs = [UInt64(22), 21].makeIterator()
  let changedSpace = Spaces.currentInventory(
    readDisplayIdentifier: { secondDisplay.uuidString },
    readSpaceID: { spaceIDs.next() },
    readInventory: { inventory },
  )
  #expect(changedSpace.displayID == 33)
  #expect(changedSpace.spaceID == nil)
}

@Test func `current inventory requires A unique online display UUID`() {
  let display = Spaces.Display(id: 11, uuid: firstDisplay, frame: .zero)
  let duplicate = Spaces.Display(id: 33, uuid: firstDisplay, frame: .zero)
  let inventory = currentFixture(displays: [display, duplicate])
  let ambiguous = resolveCurrent(inventory, display: firstDisplay.uuidString, space: 22)
  #expect(ambiguous.displayID == nil)
  #expect(ambiguous.spaceID == 22)

  let singleDisplay = currentFixture(displays: [display])
  let unknownIdentifiers: [String?] = [nil, "Main", "unknown", secondDisplay.uuidString]
  for identifier in unknownIdentifiers {
    let unknown = resolveCurrent(singleDisplay, display: identifier, space: 22)
    #expect(unknown.displayID == nil)
    #expect(unknown.spaceID == 22)
  }

  let noDisplays = resolveCurrent(currentFixture(displays: nil), display: secondDisplay.uuidString, space: 22)
  #expect(noDisplays.displayID == nil)
  #expect(noDisplays.spaceID == 22)
}

@Test func `current inventory requires A globally unique space reported current by its group`() {
  let inventory = currentFixture()
  let unknownSpaces: [UInt64?] = [nil, 0, 23, 99]
  for id in unknownSpaces {
    let unknown = resolveCurrent(inventory, display: secondDisplay.uuidString, space: id)
    #expect(unknown.displayID == 33)
    #expect(unknown.spaceID == nil)
  }

  let duplicateMembership = resolveCurrent(
    currentFixture(firstGroupOtherSpaceID: 22),
    display: secondDisplay.uuidString,
    space: 22,
  )
  #expect(duplicateMembership.displayID == 33)
  #expect(duplicateMembership.spaceID == nil)

  let noGroups = Spaces.Inventory(displays: inventory.displays, spaceGroups: nil)
  let unknownTopology = resolveCurrent(noGroups, display: secondDisplay.uuidString, space: 22)
  #expect(unknownTopology.displayID == 33)
  #expect(unknownTopology.spaceID == nil)
}

@Test func `current inventory can verify the space in A shared group`() {
  let displays = currentFixture().displays
  let rows: [[String: Any]] = [
    ["Display Identifier": "Main", "Current Space": ["id64": 22], "Spaces": [["id64": 22]]],
  ]
  let inventory = Spaces.Inventory(displays: displays, spaceGroups: Spaces.decodeSpaceGroups(rows, displays: displays))
  let current = resolveCurrent(inventory, display: "Main", space: 22)
  #expect(current.displayID == nil)
  #expect(current.spaceID == 22)
}

private func resolveCurrent(
  _ inventory: Spaces.Inventory, display: String?, space: UInt64?,
) -> Spaces.CurrentInventory {
  Spaces.currentInventory(readDisplayIdentifier: { display }, readSpaceID: { space }, readInventory: { inventory })
}

private func currentFixture(
  displays: [Spaces.Display]? = [
    Spaces.Display(id: 11, uuid: firstDisplay, frame: .zero),
    Spaces.Display(id: 33, uuid: secondDisplay, frame: .zero),
  ],
  firstGroupOtherSpaceID: UInt64 = 20,
) -> Spaces.Inventory {
  let rows: [[String: Any]] = [
    [
      "Display Identifier": firstDisplay.uuidString,
      "Current Space": ["id64": 21],
      "Spaces": [["id64": 21], ["id64": firstGroupOtherSpaceID]],
    ],
    [
      "Display Identifier": secondDisplay.uuidString,
      "Current Space": ["id64": 22],
      "Spaces": [["id64": 22], ["id64": 23]],
    ],
  ]
  return Spaces.Inventory(displays: displays, spaceGroups: Spaces.decodeSpaceGroups(rows, displays: displays))
}
