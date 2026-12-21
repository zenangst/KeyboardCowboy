import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
@testable import Spaces
import Testing

@Test func `inventory query distinguishes empty and unavailable results`() throws {
  #expect(throws: ServiceIPC.Failure.displayQueryFailed) { try InventoryQuery.displays(nil) }
  #expect(throws: ServiceIPC.Failure.spaceQueryUnavailable) { try InventoryQuery.spaces(nil) }
  #expect(try InventoryQuery.displays([]).displays.isEmpty)
  #expect(try InventoryQuery.spaces([]).groups.isEmpty)
}

@Test func `inventory query preserves display order and global frames`() throws {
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

@Test func `inventory query preserves space group order and provider membership`() throws {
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

@Test func `display selector uses online display inventory`() throws {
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

@Test func `current display projects only the verified display`() throws {
  let uuid = UUID()
  let inventory = Spaces.Inventory(displays: [
    .init(id: 12, uuid: nil, frame: .zero),
    .init(id: 30, uuid: uuid, frame: CGRect(x: -100, y: 20, width: 100, height: 200)),
  ], spaceGroups: nil)

  #expect(try InventoryQuery.currentDisplay(30, in: inventory).displays == [
    .init(id: 30, uuid: uuid, frame: .init(x: -100, y: 20, width: 100, height: 200)),
  ])

  for (id, topology) in [
    (nil as UInt32?, inventory),
    (99, inventory),
    (0, spaceInventory(displays: [0], groups: nil)),
    (30, spaceInventory(displays: [30, 30], groups: nil)),
    (30, Spaces.Inventory(displays: nil, spaceGroups: nil)),
  ] {
    #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) {
      try InventoryQuery.currentDisplay(id, in: topology)
    }
  }
}

@Test func `current space projects one row and preserves native group metadata`() throws {
  let other = spaceGroup(displayID: 12, spaceIDs: [61], currentSpaceID: 61)
  let displayUUID = UUID()
  let spaceUUID = UUID()
  let group = Spaces.SpaceGroup(
    displayIdentifier: displayUUID.uuidString,
    displayID: 30,
    displayUUID: displayUUID,
    spaces: [
      .init(
        id: 52,
        uuid: nil,
        type: 0,
        desktopNumber: 1,
        isFullscreen: false,
        isVisible: false,
      ),
      .init(
        id: .max,
        uuid: spaceUUID,
        type: 4,
        desktopNumber: nil,
        isFullscreen: true,
        isVisible: true,
      ),
    ],
    currentSpaceID: .max,
  )
  let inventory = spaceInventory(displays: [12, 30], groups: [other, group])

  #expect(try InventoryQuery.currentSpace(.max, in: inventory).groups == [
    .init(
      displayIdentifier: displayUUID.uuidString,
      displayID: 30,
      displayUUID: displayUUID,
      currentSpaceID: .max,
      spaces: [.init(id: .max, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true)],
    ),
  ])
}

@Test func `current space does not fall back to A visible space`() {
  let known = spaceGroup(displayID: 30, spaceIDs: [52, 53], currentSpaceID: 53)
  let duplicate = spaceGroup(displayID: 12, spaceIDs: [53], currentSpaceID: 53)
  let malformed = spaceGroup(displayID: 30, spaceIDs: [0], currentSpaceID: 0)
  let inventory = spaceInventory(displays: [30], groups: [known])

  for (id, topology) in [
    (nil as UInt64?, inventory),
    (99, inventory),
    (53, spaceInventory(displays: [30], groups: nil)),
    (53, spaceInventory(displays: [30, 12], groups: [known, duplicate])),
    (0, spaceInventory(displays: [30], groups: [malformed])),
  ] {
    #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) {
      try InventoryQuery.currentSpace(id, in: topology)
    }
  }
}

@Test(arguments: [
  (ServiceIPC.DisplayPosition.north, UInt32(2)), (.east, 3), (.south, 4), (.west, 5),
])
func `directional display uses axis overlap edge gap and native tie order`(
  position: ServiceIPC.DisplayPosition, expected: UInt32,
) throws {
  let displays: [Spaces.Display] = [
    .init(id: 9, uuid: nil, frame: CGRect(x: 100, y: -100, width: 100, height: 100)), // corner only
    .init(id: 1, uuid: nil, frame: CGRect(x: 0, y: 0, width: 100, height: 100)),
    .init(id: 6, uuid: nil, frame: CGRect(x: 205, y: 0, width: 100, height: 100)), // farther east
    .init(id: 2, uuid: nil, frame: CGRect(x: -30, y: -100, width: 100, height: 100)),
    .init(id: 3, uuid: nil, frame: CGRect(x: 100, y: -25, width: 400, height: 50)),
    .init(id: 7, uuid: nil, frame: CGRect(x: 100, y: 25, width: 100, height: 50)), // ties 3
    .init(id: 4, uuid: nil, frame: CGRect(x: 40, y: 100, width: 100, height: 100)),
    .init(id: 5, uuid: nil, frame: CGRect(x: -100, y: 20, width: 100, height: 100)),
  ]

  #expect(try InventoryQuery.directionalDisplay(position, from: 1, in: displays).displays.map(\.id) == [expected])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try InventoryQuery.directionalDisplay(position, from: 1, in: Array(displays.prefix(2)))
  }
  #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) {
    try InventoryQuery.directionalDisplay(position, from: nil, in: displays)
  }
}

@Test func `mouse display and space require an unambiguous native join`() throws {
  let left = Spaces.Display(id: 1, uuid: nil, frame: CGRect(x: -100, y: 0, width: 100, height: 100))
  let right = Spaces.Display(id: 2, uuid: nil, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  let mirror = Spaces.Display(id: 3, uuid: nil, frame: left.frame)
  let point = CGPoint(x: -10, y: 20)
  let displays = [left, right]
  let groups = [
    spaceGroup(displayID: 2, spaceIDs: [30], currentSpaceID: 30),
    spaceGroup(displayID: 1, spaceIDs: [10, 20], currentSpaceID: 20),
  ]
  let inventory = Spaces.Inventory(displays: displays, spaceGroups: groups)

  #expect(try InventoryQuery.mouseDisplay(at: point, in: displays).displays.map(\.id) == [1])
  #expect(try InventoryQuery.mouseSpace(at: point, in: inventory).groups.flatMap(\.spaces).map(\.id) == [20])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try InventoryQuery.mouseDisplay(at: CGPoint(x: -101, y: 99), in: displays)
  }
  #expect(throws: ServiceIPC.Failure.queryPointerUnavailable) {
    try InventoryQuery.mouseDisplay(at: point, in: displays + [mirror])
  }
  for unavailable in [
    Spaces.Inventory(displays: displays, spaceGroups: nil),
    Spaces.Inventory(displays: displays, spaceGroups: [groups[0]]),
    Spaces.Inventory(displays: displays, spaceGroups: [spaceGroup(displayID: 1, spaceIDs: [20])]),
    Spaces.Inventory(displays: displays, spaceGroups: groups + [spaceGroup(displayID: 2, spaceIDs: [20])]),
  ] {
    #expect(throws: ServiceIPC.Failure.queryPointerUnavailable) {
      try InventoryQuery.mouseSpace(at: point, in: unavailable)
    }
  }
}

@MainActor
@Test func `mouse window joins one fresh on screen row by window ID and owner`() async throws {
  let point = CGPoint(x: -10, y: 20)
  let row: [String: Any] = [
    kCGWindowNumber as String: UInt32(31), kCGWindowOwnerPID as String: pid_t(42),
    kCGWindowOwnerName as String: "Example", kCGWindowLayer as String: 0,
    kCGWindowBounds as String: CGRect(x: -20, y: 0, width: 100, height: 100).dictionaryRepresentation,
  ]
  var rows = [row]
  var trusted = true
  let sources = WindowQuery.Sources(nativeRows: { options in
    #expect(options == [.optionOnScreenOnly, .excludeDesktopElements])
    return rows
  }, isAccessibilityTrusted: { trusted }, spaceIDs: { _ in [20] }, frontmostApplication: {
    Issue.record("A pointer query must not read focus")
    return nil
  })

  let result = try await WindowQuery.mouse(using: sources, pointer: { point }, hit: { sampled in
    #expect(sampled == point)
    return (31, 42)
  })
  #expect(result.windows.map(\.id) == [31])
  #expect(result.focusedWindowID == nil)
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await WindowQuery.mouse(using: sources, pointer: { point }, hit: { _ in nil })
  }
  for snapshot in [[], [row.merging([kCGWindowOwnerPID as String: pid_t(43)]) { _, updated in updated }], [row, row]] {
    rows = snapshot
    await #expect(throws: ServiceIPC.Failure.queryPointerUnavailable) {
      try await WindowQuery.mouse(using: sources, pointer: { point }, hit: { _ in (31, 42) })
    }
  }
  trusted = false
  await #expect(throws: ServiceIPC.Failure.accessibilityRequired) {
    try await WindowQuery.mouse(using: sources, pointer: { point }, hit: { _ in
      Issue.record("Untrusted queries must not hit-test")
      return nil
    })
  }
}

@Test func `index queries use verified order instead of native I ds or inventory order`() throws {
  let displayUUID = UUID()
  let spaceUUID = UUID()
  let group = Spaces.SpaceGroup(
    displayIdentifier: displayUUID.uuidString, displayID: 30, displayUUID: displayUUID, spaces: [
      .init(id: 52, uuid: nil, type: 0, desktopNumber: 1, isFullscreen: false, isVisible: false),
      .init(id: .max, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true),
    ], currentSpaceID: .max,
  )
  let inventory = Spaces.Inventory(displays: [
    .init(id: 1, uuid: nil, frame: .zero),
    .init(id: 30, uuid: displayUUID, frame: CGRect(x: -100, y: 20, width: 100, height: 200)),
  ], spaceGroups: [spaceGroup(displayID: 1, spaceIDs: [2]), group])
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30, 1], spaceIDs: [52, .max, 2])

  #expect(try InventoryQuery.displayAtIndex(1, in: snapshot).displays == [
    .init(id: 30, uuid: displayUUID, frame: .init(x: -100, y: 20, width: 100, height: 200)),
  ])
  #expect(try InventoryQuery.spaceAtIndex(2, in: snapshot).groups == [
    .init(
      displayIdentifier: displayUUID.uuidString,
      displayID: 30,
      displayUUID: displayUUID,
      currentSpaceID: .max,
      spaces: [.init(id: .max, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true)],
    ),
  ])
  #expect(try InventoryQuery.display(1, in: inventory.displays).displays.map(\.id) == [1])
  #expect(try InventoryQuery.spaces(.id(2), in: inventory).groups.flatMap(\.spaces).map(\.id) == [2])
  #expect(try InventoryQuery.displays(inventory.displays).displays.map(\.id) == [1, 30])
  #expect(try InventoryQuery.spaces(inventory.spaceGroups).groups.flatMap(\.spaces).map(\.id) == [2, 52, .max])
}

@Test func `display indexes exclude online displays outside the managed order`() throws {
  let inventory = spaceInventory(displays: [12, 30], groups: nil)
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30], spaceIDs: nil)

  #expect(try InventoryQuery.displayAtIndex(1, in: snapshot).displays.map(\.id) == [30])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) { try InventoryQuery.displayAtIndex(2, in: snapshot) }
}

@Test func `index queries distinguish unknown order from out of range and invalid indexes`() {
  let known = spaceInventory(displays: [30], groups: [spaceGroup(displayID: 30, spaceIDs: [52])])
  let empty = spaceInventory(displays: [], groups: [])
  let missing = Spaces.Inventory(displays: nil, spaceGroups: nil)
  let duplicate = spaceInventory(displays: [30, 30], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52]),
    spaceGroup(displayID: 12, spaceIDs: [52]),
  ])
  let zero = spaceInventory(displays: [0], groups: [spaceGroup(displayID: 0, spaceIDs: [0])])

  let unavailable: [Spaces.OrderedInventory] = [
    .init(inventory: known, displayIDs: nil, spaceIDs: nil),
    .init(inventory: known, displayIDs: [12], spaceIDs: [53]),
    .init(inventory: missing, displayIDs: [], spaceIDs: []),
    .init(inventory: duplicate, displayIDs: [30, 30], spaceIDs: [52, 52]),
    .init(inventory: duplicate, displayIDs: [30, 12], spaceIDs: [52, 53]),
    .init(inventory: zero, displayIDs: [0], spaceIDs: [0]),
  ]
  for snapshot in unavailable {
    #expect(throws: ServiceIPC.Failure.queryOrderUnavailable) {
      try InventoryQuery.displayAtIndex(.max, in: snapshot)
    }
    #expect(throws: ServiceIPC.Failure.queryOrderUnavailable) {
      try InventoryQuery.spaceAtIndex(.max, in: snapshot)
    }
  }
  let available: [Spaces.OrderedInventory] = [
    .init(inventory: known, displayIDs: [30], spaceIDs: [52]),
    .init(inventory: empty, displayIDs: [], spaceIDs: []),
  ]
  for snapshot in available {
    #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
      try InventoryQuery.displayAtIndex(2, in: snapshot)
    }
    #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
      try InventoryQuery.spaceAtIndex(.max, in: snapshot)
    }
  }
  let unknown = Spaces.OrderedInventory(inventory: known, displayIDs: nil, spaceIDs: nil)
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try InventoryQuery.displayAtIndex(0, in: unknown) }
  #expect(throws: ServiceIPC.Failure.invalidRequest) { try InventoryQuery.spaceAtIndex(0, in: unknown) }

  let partial = Spaces.OrderedInventory(inventory: known, displayIDs: [30], spaceIDs: [])
  #expect(throws: ServiceIPC.Failure.queryOrderUnavailable) { try InventoryQuery.spaceAtIndex(1, in: partial) }
}
