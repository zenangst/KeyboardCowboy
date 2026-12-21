import Foundation
@testable import Spaces
import Testing

private let firstDisplay = UUID(uuidString: "82985082-9DBF-4DA1-B6D8-9CBA99F8ECE6")!
private let secondDisplay = UUID(uuidString: "6DE8AE9F-B584-4F73-8F8B-5EA73DA1937F")!
private let displayIdentifiers = [secondDisplay.uuidString, firstDisplay.uuidString]
private let onlineDisplays = [
  Spaces.Display(id: 11, uuid: firstDisplay, frame: .zero),
  Spaces.Display(id: 33, uuid: secondDisplay, frame: .zero),
]

private func spaceRows(secondDesktopID: Int = 200) -> [[String: Any]] {
  [
    ["Display Identifier": firstDisplay.uuidString, "Spaces": [
      ["id64": 42, "type": 0], ["id64": UInt64.max, "type": 4], ["id64": 5, "type": 0],
    ]],
    ["Display Identifier": secondDisplay.uuidString, "Spaces": [["id64": secondDesktopID, "type": 0]]],
  ]
}

private func inventory(
  displays: [Spaces.Display]? = onlineDisplays, rows: [[String: Any]]? = spaceRows(),
) -> Spaces.Inventory {
  Spaces.Inventory(displays: displays, spaceGroups: Spaces.decodeSpaceGroups(rows, displays: displays))
}

private func displaySample(
  _ displays: [Spaces.Display]? = onlineDisplays, mirrors: [UInt32: UInt32] = [:],
) -> [UInt32: Spaces.OnlineDisplayIdentity]? {
  guard let displays, Set(displays.map(\.id)).count == displays.count else { return nil }

  return Dictionary(uniqueKeysWithValues: displays.map { display in
    (display.id, Spaces.OnlineDisplayIdentity(uuid: display.uuid, mirrorsDisplayID: mirrors[display.id]))
  })
}

@Test func `ordered inventory uses each native order and includes fullscreen spaces`() {
  var calls: [String] = []
  let snapshot = Spaces.orderedInventory(
    readDisplayIdentifiers: {
      calls.append("display")
      return calls.count == 1 ? displayIdentifiers : displayIdentifiers.map { $0.lowercased() }
    },
    readOnlineDisplayIdentities: {
      calls.append("online")
      return displaySample()
    },
    readSpaceRows: {
      calls.append("spaces")
      return spaceRows()
    },
    readInventory: {
      calls.append("inventory")
      return inventory()
    },
  )
  #expect(calls == ["display", "online", "spaces", "inventory", "spaces", "online", "display"])
  #expect(snapshot.inventory.displays?.map(\.id) == [11, 33])
  #expect(snapshot.displayIDs == [33, 11])
  #expect(snapshot.inventory.spaceGroups?.map(\.displayID) == [11, 33])
  #expect(snapshot.inventory.spaceGroups?.map { $0.spaces.map(\.desktopNumber) } == [[1, nil, 2], [1]])
  #expect(snapshot.spaceIDs == [42, UInt64.max, 5, 200])
}

@Test func `relative inventory brackets one ordered snapshot with global signals`() {
  var calls: [String] = []
  let rows = relativeSpaceRows()
  let snapshot = Spaces.relativeInventory(
    readDisplayIdentifier: {
      calls.append("active display")
      return calls.count == 1 ? secondDisplay.uuidString.lowercased() : secondDisplay.uuidString
    },
    readSpaceID: {
      calls.append("active space")
      return UInt64.max
    },
    readOrderedInventory: {
      Spaces.orderedInventory(
        readDisplayIdentifiers: {
          calls.append("display order")
          return displayIdentifiers
        },
        readOnlineDisplayIdentities: { displaySample() },
        readSpaceRows: {
          calls.append("space order")
          return rows
        },
        readInventory: {
          calls.append("inventory")
          return inventory(rows: rows)
        },
      )
    },
  )
  #expect(calls == ["active display", "active space", "display order", "space order", "inventory",
                    "space order", "display order", "active space", "active display"])
  #expect(snapshot.ordered.inventory.displays?.map(\.id) == [11, 33])
  #expect(snapshot.ordered.inventory.spaceGroups?.map(\.currentSpaceID) == [UInt64.max, 200])
  #expect(snapshot.ordered.displayIDs == [33, 11])
  #expect(snapshot.ordered.spaceIDs == [42, UInt64.max, 5, 200])
  #expect(snapshot.displayID == 33)
  #expect(snapshot.spaceID == UInt64.max)
}

@Test func `relative inventory keeps verified order when an anchor changes or disappears`() {
  let rows = relativeSpaceRows()
  let ordered = Spaces.orderedInventory(readDisplayIdentifiers: { displayIdentifiers },
                                        readOnlineDisplayIdentities: { displaySample() },
                                        readSpaceRows: { rows }, readInventory: { inventory(rows: rows) })
  for displayAfter in [firstDisplay.uuidString, nil] {
    var displays = [secondDisplay.uuidString, displayAfter].makeIterator()
    let snapshot = Spaces.relativeInventory(readDisplayIdentifier: { displays.next() ?? nil },
                                            readSpaceID: { UInt64.max }, readOrderedInventory: { ordered })
    #expect(snapshot.displayID == nil)
    #expect(snapshot.spaceID == UInt64.max)
    #expect(snapshot.ordered.displayIDs == [33, 11])
    #expect(snapshot.ordered.spaceIDs == [42, UInt64.max, 5, 200])
  }

  for spaceAfter in [UInt64(200), nil] {
    var spaces = [UInt64.max, spaceAfter].makeIterator()
    let snapshot = Spaces.relativeInventory(readDisplayIdentifier: { secondDisplay.uuidString },
                                            readSpaceID: { spaces.next() ?? nil }, readOrderedInventory: { ordered })
    #expect(snapshot.displayID == 33)
    #expect(snapshot.spaceID == nil)
    #expect(snapshot.ordered.displayIDs == [33, 11])
    #expect(snapshot.ordered.spaceIDs == [42, UInt64.max, 5, 200])
  }
}

@Test func `relative inventory can verify anchors without verified order`() {
  let rows = relativeSpaceRows()
  let snapshot = Spaces.relativeInventory(
    readDisplayIdentifier: { secondDisplay.uuidString },
    readSpaceID: { UInt64.max },
    readOrderedInventory: {
      Spaces.orderedInventory(readDisplayIdentifiers: { nil }, readOnlineDisplayIdentities: { displaySample() },
                              readSpaceRows: { nil }, readInventory: { inventory(rows: rows) })
    },
  )
  #expect(snapshot.ordered.displayIDs == nil)
  #expect(snapshot.ordered.spaceIDs == nil)
  #expect(snapshot.displayID == 33)
  #expect(snapshot.spaceID == UInt64.max)
}

private func relativeSpaceRows() -> [[String: Any]] {
  var rows = spaceRows()
  rows[0]["Current Space"] = ["id64": UInt64.max]
  rows[1]["Current Space"] = ["id64": 200]
  return rows
}

@Test func `ordered inventory requires unique online ID for each native display`() {
  let duplicateUUID = Spaces.Display(id: 55, uuid: firstDisplay, frame: .zero)
  let duplicateID = Spaces.Display(id: 11, uuid: nil, frame: .zero)
  let candidates: [[Spaces.Display]?] = [nil, [onlineDisplays[0]], onlineDisplays + [duplicateUUID],
                                         onlineDisplays + [duplicateID]]
  for displays in candidates {
    let snapshot = Spaces.orderedInventory(readDisplayIdentifiers: { displayIdentifiers },
                                           readOnlineDisplayIdentities: { displaySample(displays) },
                                           readSpaceRows: { spaceRows() },
                                           readInventory: { inventory(displays: displays) })
    #expect(snapshot.displayIDs == nil)
    #expect(snapshot.spaceIDs == [42, UInt64.max, 5, 200])
  }

  for identifiers in [nil, ["Main"], [firstDisplay.uuidString, firstDisplay.uuidString.lowercased()]] {
    let snapshot = Spaces.orderedInventory(readDisplayIdentifiers: { identifiers },
                                           readOnlineDisplayIdentities: { displaySample() },
                                           readSpaceRows: { spaceRows() }, readInventory: { inventory() })
    #expect(snapshot.displayIDs == nil)
    #expect(snapshot.spaceIDs == [42, UInt64.max, 5, 200])
  }
}

@Test func `ordered inventory rejects duplicate and nonpositive space IDs`() {
  for id in [42, 0, -1] {
    let rows = spaceRows(secondDesktopID: id)
    let snapshot = Spaces.orderedInventory(readDisplayIdentifiers: { displayIdentifiers },
                                           readOnlineDisplayIdentities: { displaySample() },
                                           readSpaceRows: { rows }, readInventory: { inventory(rows: rows) })
    #expect(snapshot.displayIDs == [33, 11])
    #expect(snapshot.spaceIDs == nil)
  }
}

@Test func `ordered inventory rejects only the order that changed`() {
  var nativeDisplayReads = [displayIdentifiers, Array(displayIdentifiers.reversed())].makeIterator()
  let changedDisplays = Spaces.orderedInventory(
    readDisplayIdentifiers: { nativeDisplayReads.next() },
    readOnlineDisplayIdentities: { displaySample() },
    readSpaceRows: { spaceRows() },
    readInventory: { inventory() },
  )
  #expect(changedDisplays.displayIDs == nil)
  #expect(changedDisplays.spaceIDs == [42, UInt64.max, 5, 200])

  var nativeSpaceReads = [spaceRows(), Array(spaceRows().reversed())].makeIterator()
  let changedSpaces = Spaces.orderedInventory(
    readDisplayIdentifiers: { displayIdentifiers },
    readOnlineDisplayIdentities: { displaySample() },
    readSpaceRows: { nativeSpaceReads.next() },
    readInventory: { inventory() },
  )
  #expect(changedSpaces.displayIDs == [33, 11])
  #expect(changedSpaces.spaceIDs == nil)
  #expect(changedSpaces.inventory.spaceGroups?.map(\.displayID) == [11, 33])
}

@Test func `ordered inventory rejects display reconnect with the same native UUID`() {
  let reconnected = [onlineDisplays[0], Spaces.Display(id: 55, uuid: secondDisplay, frame: .zero)]
  var samples = [displaySample(), displaySample(reconnected)].makeIterator()
  let changed = Spaces.orderedInventory(
    readDisplayIdentifiers: { displayIdentifiers },
    readOnlineDisplayIdentities: { samples.next() ?? nil },
    readSpaceRows: { spaceRows() },
    readInventory: { inventory(displays: reconnected) },
  )
  #expect(changed.displayIDs == nil)
  #expect(changed.spaceIDs == [42, UInt64.max, 5, 200])

  let inventoryMismatch = Spaces.orderedInventory(
    readDisplayIdentifiers: { displayIdentifiers },
    readOnlineDisplayIdentities: { displaySample() },
    readSpaceRows: { spaceRows() },
    readInventory: { inventory(displays: reconnected) },
  )
  #expect(inventoryMismatch.displayIDs == nil)
  #expect(inventoryMismatch.inventory.displays?.map(\.id) == [11, 55])
  #expect(inventoryMismatch.spaceIDs == [42, UInt64.max, 5, 200])
}

@Test func `ordered inventory rejects partial or empty native order with eligible displays`() {
  for identifiers in [[firstDisplay.uuidString], []] {
    let snapshot = Spaces.orderedInventory(
      readDisplayIdentifiers: { identifiers },
      readOnlineDisplayIdentities: { displaySample() },
      readSpaceRows: { spaceRows() },
      readInventory: { inventory() },
    )
    #expect(snapshot.displayIDs == nil)
    #expect(snapshot.spaceIDs == [42, UInt64.max, 5, 200])
  }
}

@Test func `ordered inventory allows omitting an explicitly verified mirror follower`() {
  let snapshot = Spaces.orderedInventory(
    readDisplayIdentifiers: { [firstDisplay.uuidString] },
    readOnlineDisplayIdentities: { displaySample(mirrors: [33: 11]) },
    readSpaceRows: { spaceRows() },
    readInventory: { inventory() },
  )
  #expect(snapshot.displayIDs == [11])
  #expect(snapshot.inventory.displays?.map(\.id) == [11, 33])
  #expect(snapshot.spaceIDs == [42, UInt64.max, 5, 200])

  var samples = [displaySample(mirrors: [33: 11]), displaySample()].makeIterator()
  let changed = Spaces.orderedInventory(
    readDisplayIdentifiers: { [firstDisplay.uuidString] },
    readOnlineDisplayIdentities: { samples.next() ?? nil },
    readSpaceRows: { spaceRows() },
    readInventory: { inventory() },
  )
  #expect(changed.displayIDs == nil)
  #expect(changed.spaceIDs == [42, UInt64.max, 5, 200])
}

@Test func `ordered inventory distinguishes empty order from unavailable order`() {
  let empty = Spaces.orderedInventory(readDisplayIdentifiers: { [] },
                                      readOnlineDisplayIdentities: { [:] }, readSpaceRows: { [] },
                                      readInventory: { inventory(displays: [], rows: []) })
  #expect(empty.displayIDs == [])
  #expect(empty.spaceIDs == [])

  let unavailable = Spaces.orderedInventory(readDisplayIdentifiers: { nil },
                                            readOnlineDisplayIdentities: { nil }, readSpaceRows: { nil },
                                            readInventory: { inventory(displays: [], rows: []) })
  #expect(unavailable.displayIDs == nil)
  #expect(unavailable.spaceIDs == nil)
  #expect(unavailable.inventory.displays?.isEmpty == true)
  #expect(unavailable.inventory.spaceGroups?.isEmpty == true)
}

@Test(.enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27))
@MainActor func `ordered inventory is unavailable on unsupported systems`() {
  let snapshot = Spaces.orderedInventory()
  #expect(snapshot.displayIDs == nil)
  #expect(snapshot.spaceIDs == nil)
}
