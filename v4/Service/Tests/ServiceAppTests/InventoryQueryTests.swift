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

@Test func currentDisplayProjectsOnlyTheVerifiedDisplay() throws {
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

@Test func currentSpaceProjectsOneRowAndPreservesNativeGroupMetadata() throws {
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
        isVisible: false
      ),
      .init(
        id: .max,
        uuid: spaceUUID,
        type: 4,
        desktopNumber: nil,
        isFullscreen: true,
        isVisible: true
      ),
    ],
    currentSpaceID: .max
  )
  let inventory = spaceInventory(displays: [12, 30], groups: [other, group])

  #expect(try InventoryQuery.currentSpace(.max, in: inventory).groups == [
    .init(
      displayIdentifier: displayUUID.uuidString,
      displayID: 30,
      displayUUID: displayUUID,
      currentSpaceID: .max,
      spaces: [.init(id: .max, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true)]
    ),
  ])
}

@Test func currentSpaceDoesNotFallBackToAVisibleSpace() {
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
func directionalDisplayUsesAxisOverlapEdgeGapAndNativeTieOrder(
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

@Test func mouseDisplayAndSpaceRequireAnUnambiguousNativeJoin() throws {
  let left = Spaces.Display(id: 1, uuid: nil, frame: CGRect(x: -100, y: 0, width: 100, height: 100))
  let right = Spaces.Display(id: 2, uuid: nil, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  let mirror = Spaces.Display(id: 3, uuid: nil, frame: left.frame)
  let point = CGPoint(x: -10, y: 20)
  let displays = [left, right]
  let groups = [
    spaceGroup(displayID: 2, spaceIDs: [30], currentSpaceID: 30),
    spaceGroup(displayID: 1, spaceIDs: [10, 20], currentSpaceID: 20)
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
@Test func mouseWindowJoinsOneFreshOnScreenRowByWindowIDAndOwner() async throws {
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

  let result = try await WindowQuery.mouse(using: sources, pointer: { point }) { sampled in
    #expect(sampled == point)
    return (31, 42)
  }
  #expect(result.windows.map(\.id) == [31])
  #expect(result.focusedWindowID == nil)
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await WindowQuery.mouse(using: sources, pointer: { point }) { _ in nil }
  }
  for snapshot in [[], [row.merging([kCGWindowOwnerPID as String: pid_t(43)]) { _, updated in updated }], [row, row]] {
    rows = snapshot
    await #expect(throws: ServiceIPC.Failure.queryPointerUnavailable) {
      try await WindowQuery.mouse(using: sources, pointer: { point }) { _ in (31, 42) }
    }
  }
  trusted = false
  await #expect(throws: ServiceIPC.Failure.accessibilityRequired) {
    try await WindowQuery.mouse(using: sources, pointer: { point }) { _ in
      Issue.record("Untrusted queries must not hit-test")
      return nil
    }
  }
}

@Test func indexQueriesUseVerifiedOrderInsteadOfNativeIDsOrInventoryOrder() throws {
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
      spaces: [.init(id: .max, uuid: spaceUUID, type: 4, desktopNumber: nil, isFullscreen: true, isVisible: true)]
    ),
  ])
  #expect(try InventoryQuery.display(1, in: inventory.displays).displays.map(\.id) == [1])
  #expect(try InventoryQuery.spaces(.id(2), in: inventory).groups.flatMap(\.spaces).map(\.id) == [2])
  #expect(try InventoryQuery.displays(inventory.displays).displays.map(\.id) == [1, 30])
  #expect(try InventoryQuery.spaces(inventory.spaceGroups).groups.flatMap(\.spaces).map(\.id) == [2, 52, .max])
}

@Test func displayIndexesExcludeOnlineDisplaysOutsideTheManagedOrder() throws {
  let inventory = spaceInventory(displays: [12, 30], groups: nil)
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30], spaceIDs: nil)

  #expect(try InventoryQuery.displayAtIndex(1, in: snapshot).displays.map(\.id) == [30])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) { try InventoryQuery.displayAtIndex(2, in: snapshot) }
}

@Test func indexQueriesDistinguishUnknownOrderFromOutOfRangeAndInvalidIndexes() {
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

@Test func orderedSelectorsUseVerifiedExtremaWithoutACurrentTarget() throws {
  let inventory = spaceInventory(displays: [12, 30, 25, 60], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52, 53, 54], currentSpaceID: 53),
  ])
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30, 25, 12], spaceIDs: [52, 53, 54])

  #expect(try InventoryQuery.displayOrdered(.first, in: snapshot).displays.map(\.id) == [30])
  #expect(try InventoryQuery.displayOrdered(.last, in: snapshot).displays.map(\.id) == [12])
  #expect(try InventoryQuery.spaceOrdered(.first, in: snapshot).groups.flatMap(\.spaces).map(\.id) == [52])
  #expect(try InventoryQuery.spaceOrdered(.last, in: snapshot).groups.flatMap(\.spaces).map(\.id) == [54])
}

@Test func orderedDisplayNeighborsFollowArrangementWithoutWrapping() throws {
  let inventory = spaceInventory(displays: [12, 30, 25], groups: nil)
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30, 25, 12], spaceIDs: nil)

  #expect(try InventoryQuery.displayOrdered(.prev, in: snapshot, currentID: 25).displays.map(\.id) == [30])
  #expect(try InventoryQuery.displayOrdered(.next, in: snapshot, currentID: 25).displays.map(\.id) == [12])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try InventoryQuery.displayOrdered(.prev, in: snapshot, currentID: 30)
  }
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try InventoryQuery.displayOrdered(.next, in: snapshot, currentID: 12)
  }
}

@Test func orderedSpaceNeighborsIncludeFullscreenAndCrossDisplaysWithoutWrapping() throws {
  let fullscreen = Spaces.Space(
    id: .max,
    uuid: UUID(),
    type: 4,
    desktopNumber: nil,
    isFullscreen: true,
    isVisible: false
  )
  let first = Spaces.SpaceGroup(displayIdentifier: "display-30", displayID: 30, displayUUID: nil, spaces: [
    .init(id: 52, uuid: nil, type: 0, desktopNumber: 1, isFullscreen: false, isVisible: true),
    fullscreen,
  ], currentSpaceID: 52)
  let second = spaceGroup(displayID: 12, spaceIDs: [61], currentSpaceID: 61)
  let inventory = spaceInventory(displays: [12, 30], groups: [first, second])
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30, 12], spaceIDs: [52, .max, 61])

  let next = try InventoryQuery.spaceOrdered(.next, in: snapshot, currentID: 52)
  #expect(next.groups == [.init(
    displayIdentifier: first.displayIdentifier, displayID: 30, displayUUID: nil, currentSpaceID: 52,
    spaces: [.init(
      id: .max,
      uuid: fullscreen.uuid,
      type: 4,
      desktopNumber: nil,
      isFullscreen: true,
      isVisible: false
    )],
  )])
  #expect(try InventoryQuery.spaceOrdered(.prev, in: snapshot, currentID: 61) == next)
  let across = try InventoryQuery.spaceOrdered(.next, in: snapshot, currentID: .max)
  #expect(across.groups.map(\.displayID) == [12])
  #expect(across.groups.flatMap(\.spaces).map(\.id) == [61])
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try InventoryQuery.spaceOrdered(.prev, in: snapshot, currentID: 52)
  }
  #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try InventoryQuery.spaceOrdered(.next, in: snapshot, currentID: 61)
  }
}

@Test func orderedSelectorsDistinguishMissingCurrentFromUnavailableAndEmptyOrder() {
  let inventory = spaceInventory(displays: [30, 12], groups: [spaceGroup(displayID: 30, spaceIDs: [52, 53])])
  let known = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30], spaceIDs: [52, 53])
  for selector in [ServiceIPC.OrderedSelector.prev, .next] {
    for id in [nil as UInt32?, 0, 12, 99] {
      #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) {
        try InventoryQuery.displayOrdered(selector, in: known, currentID: id)
      }
    }
    for id in [nil as UInt64?, 0, 99] {
      #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) {
        try InventoryQuery.spaceOrdered(selector, in: known, currentID: id)
      }
    }
  }

  let empty = Spaces.OrderedInventory(
    inventory: spaceInventory(displays: [], groups: []),
    displayIDs: [],
    spaceIDs: []
  )
  let unavailable: [Spaces.OrderedInventory] = [
    .init(inventory: inventory, displayIDs: nil, spaceIDs: nil),
    .init(inventory: inventory, displayIDs: [30, 30], spaceIDs: [52, 52]),
    .init(inventory: inventory, displayIDs: [99], spaceIDs: [52]),
  ]
  for selector in [ServiceIPC.OrderedSelector.first, .last, .prev, .next] {
    let emptyFailure: ServiceIPC.Failure = selector.requiresCurrent ? .queryCurrentUnavailable : .queryTargetNotFound
    #expect(throws: emptyFailure) {
      try InventoryQuery.displayOrdered(selector, in: empty)
    }
    #expect(throws: emptyFailure) {
      try InventoryQuery.spaceOrdered(selector, in: empty)
    }
    for snapshot in unavailable {
      #expect(throws: ServiceIPC.Failure.queryOrderUnavailable) {
        try InventoryQuery.displayOrdered(selector, in: snapshot)
      }
      #expect(throws: ServiceIPC.Failure.queryOrderUnavailable) {
        try InventoryQuery.spaceOrdered(selector, in: snapshot)
      }
    }
  }
}

@Test func spaceSelectorsRetainGroupMetadataAndDistinguishKnownEmpty() throws {
  let group = spaceGroup(displayID: 30, spaceIDs: [52, 53], currentSpaceID: 53)
  let empty = spaceGroup(displayID: 12, spaceIDs: [])
  let inventory = spaceInventory(displays: [30, 12], groups: [group, empty])

  let all = try InventoryQuery.spaces(inventory.spaceGroups)
  let selected = try InventoryQuery.spaces(.id(52), in: inventory)
  #expect(selected.groups == [
    .init(
      displayIdentifier: group.displayIdentifier,
      displayID: 30,
      displayUUID: nil,
      currentSpaceID: 53,
      spaces: [all.groups[0].spaces[0]]
    ),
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

@MainActor
@Test func displayOwnerBySpaceDistinguishesUnknownFromUnverifiedOwnership() async throws {
  let group = spaceGroup(displayID: 30, spaceIDs: [52, 53])
  let known = spaceInventory(displays: [12, 30], groups: [group])
  let owner = try await InventoryQuery.displayOwner(.space(52), inventory: { known })
  #expect(owner.displays.map(\.id) == [30])
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await InventoryQuery.displayOwner(.space(99), inventory: { known })
  }

  let shared = Spaces.SpaceGroup(
    displayIdentifier: "Main",
    displayID: nil,
    displayUUID: nil,
    spaces: group.spaces,
    currentSpaceID: 53
  )
  let uuid = UUID()
  let previous = Spaces.SpaceGroup(
    displayIdentifier: uuid.uuidString,
    displayID: 30,
    displayUUID: uuid,
    spaces: group.spaces,
    currentSpaceID: 53
  )
  let unavailable = [
    spaceInventory(displays: [30], groups: nil),
    spaceInventory(displays: [12, 30], groups: [shared]),
    spaceInventory(displays: [30, 12], groups: [group, spaceGroup(displayID: 12, spaceIDs: [52])]),
    spaceInventory(displays: [12], groups: [group]),
    spaceInventory(displays: [30, 30], groups: [group]),
    Spaces.Inventory(displays: nil, spaceGroups: [group]),
    Spaces.Inventory(displays: [.init(id: 30, uuid: UUID(), frame: .zero)], spaceGroups: [previous]),
  ]
  for topology in unavailable {
    await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
      try await InventoryQuery.displayOwner(.space(52), inventory: { topology })
    }
  }
}

@MainActor
@Test func spacesForWindowPreserveNativeGroupsAndOrderWithoutUnselectedRows() async throws {
  let first = spaceGroup(displayID: 30, spaceIDs: [54, 53, 52], currentSpaceID: 53)
  let second = spaceGroup(displayID: 12, spaceIDs: [62, 61], currentSpaceID: 61)
  let unrelated = spaceGroup(displayID: 25, spaceIDs: [70])
  let shared = Spaces.SpaceGroup(
    displayIdentifier: "Main",
    displayID: nil,
    displayUUID: nil,
    spaces: second.spaces,
    currentSpaceID: second.currentSpaceID
  )
  let sources = relationshipSources(spaceIDs: [62, 52, 54])
  let topology = spaceInventory(displays: [12, 30, 25], groups: [first, unrelated, shared])
  let spaces = try await InventoryQuery.spaces(forWindow: 31, using: sources, inventory: { topology })
  let all = try InventoryQuery.spaces(topology.spaceGroups)
  #expect(spaces.groups == [
    .init(
      displayIdentifier: first.displayIdentifier,
      displayID: 30,
      displayUUID: nil,
      currentSpaceID: 53,
      spaces: [all.groups[0].spaces[0], all.groups[0].spaces[2]]
    ),
    .init(
      displayIdentifier: "Main",
      displayID: nil,
      displayUUID: nil,
      currentSpaceID: 61,
      spaces: [all.groups[2].spaces[0]]
    ),
  ])
}

@MainActor
@Test func windowDetailsShareTheInitialMembershipReadForDisplayIDAndSpaceIDs() async throws {
  let topology = spaceInventory(displays: [.max], groups: [spaceGroup(displayID: .max, spaceIDs: [52, .max])])
  var sources = relationshipSources(spaceIDs: nil)
  var membershipReads = 0
  sources.spaceIDs = { _ in
    membershipReads += 1
    // The source's raw order and duplicates are preserved in the first snapshot.
    return membershipReads == 1 ? [.max, 52, .max] : [52, .max]
  }
  let inventory: @MainActor () -> Spaces.Inventory = {
    #expect(membershipReads == 1)
    return topology
  }

  let details = try await WindowDetailsQuery.query(
    31,
    fields: [.spaceIDs, .displayID],
    using: sources,
    inventory: inventory
  )
  #expect(details.fields == ["spaceIDs": .spaceIDs([.max, 52, .max]), "displayID": .integer(Int64(UInt32.max))])
  #expect(membershipReads == 2)

  membershipReads = 0
  let displayOnly = try await WindowDetailsQuery.query(31, fields: [.displayID], using: sources, inventory: inventory)
  #expect(displayOnly.fields == ["displayID": .integer(Int64(UInt32.max))])
  #expect(membershipReads == 2)
}

@MainActor
@Test func displayOwnerByWindowRequiresEverySpaceToResolveToOneOnlineDisplay() async throws {
  let first = spaceGroup(displayID: 30, spaceIDs: [52, 53])
  let sources = relationshipSources(spaceIDs: [53, 52])
  let known = spaceInventory(displays: [12, 30], groups: [first])
  let owner = try await InventoryQuery.displayOwner(.window(31), using: sources, inventory: { known })
  #expect(owner.displays.map(\.id) == [30])

  let shared = Spaces.SpaceGroup(
    displayIdentifier: "Main",
    displayID: nil,
    displayUUID: nil,
    spaces: [first.spaces[1]],
    currentSpaceID: nil
  )
  let partial = spaceGroup(displayID: 30, spaceIDs: [52])
  let unavailable = [
    spaceInventory(displays: [30, 12], groups: [partial, spaceGroup(displayID: 12, spaceIDs: [53])]),
    spaceInventory(displays: [30, 12], groups: [partial, shared]),
    spaceInventory(displays: [12], groups: [first]),
  ]
  for topology in unavailable {
    await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
      try await InventoryQuery.displayOwner(.window(31), using: sources, inventory: { topology })
    }
    let details = try await WindowDetailsQuery.query(31, fields: [.displayID], using: sources, inventory: { topology })
    #expect(details.fields == ["displayID": .null])
  }
}

@MainActor
@Test func reverseWindowQueriesRejectIncompleteOrAmbiguousMembership() async throws {
  let sources = relationshipSources(spaceIDs: [52, 53])
  let partial = spaceGroup(displayID: 30, spaceIDs: [52])
  let complete = spaceGroup(displayID: 30, spaceIDs: [52, 53])
  let duplicate = spaceGroup(displayID: 12, spaceIDs: [52])
  let unavailable = [
    spaceInventory(displays: [30], groups: nil),
    spaceInventory(displays: [30], groups: [partial]),
    spaceInventory(displays: [30, 12], groups: [partial, duplicate]),
    spaceInventory(displays: [30, 12], groups: [complete, duplicate]),
  ]
  for topology in unavailable {
    await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
      try await InventoryQuery.spaces(forWindow: 31, using: sources, inventory: { topology })
    }
    await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
      try await InventoryQuery.displayOwner(.window(31), using: sources, inventory: { topology })
    }
    let details = try await WindowDetailsQuery.query(31, fields: [.displayID], using: sources, inventory: { topology })
    #expect(details.fields == ["displayID": .null])
  }
}

@MainActor
@Test func reverseWindowQueriesDistinguishMissingWindowsAndEmptyMembership() async throws {
  let inventory: @MainActor () -> Spaces.Inventory = {
    Issue.record("Topology is unnecessary without a verified, nonempty membership list")
    return Spaces.Inventory(displays: nil, spaceGroups: nil)
  }
  let empty = relationshipSources(spaceIDs: [])
  let spaces = try await InventoryQuery.spaces(forWindow: 31, using: empty, inventory: inventory)
  #expect(spaces.groups.isEmpty)
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await InventoryQuery.displayOwner(.window(31), using: empty, inventory: inventory)
  }
  let emptyDetails = try await WindowDetailsQuery.query(
    31, fields: [.displayID, .spaceIDs], using: empty, inventory: inventory,
  )
  #expect(emptyDetails.fields == ["displayID": .null, "spaceIDs": .spaceIDs([])])

  var sources = relationshipSources(spaceIDs: nil)
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await InventoryQuery.spaces(forWindow: 31, using: sources, inventory: inventory)
  }
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await InventoryQuery.displayOwner(.window(31), using: sources, inventory: inventory)
  }
  let details = try await WindowDetailsQuery.query(
    31,
    fields: [.displayID, .spaceIDs],
    using: sources,
    inventory: inventory
  )
  #expect(details.fields == ["displayID": .null, "spaceIDs": .null])
  sources.spaceIDs = { _ in
    Issue.record("Membership should only be read for a verified window")
    return []
  }
  sources.nativeRows = { _ in [] }
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await InventoryQuery.spaces(forWindow: 31, using: sources, inventory: inventory)
  }
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await InventoryQuery.displayOwner(.window(31), using: sources, inventory: inventory)
  }
  sources.nativeRows = { _ in nil }
  await #expect(throws: ServiceIPC.Failure.windowQueryFailed) {
    try await InventoryQuery.spaces(forWindow: 31, using: sources, inventory: inventory)
  }
}

@MainActor
@Test(arguments: [false, true])
func reverseQueriesRejectWindowChangesAcrossTopologyRead(ownerChanged: Bool) async throws {
  var changed = false
  var sources = relationshipSources(spaceIDs: [52])
  let nativeRows = sources.nativeRows
  sources.nativeRows = { id in
    nativeRows(id)?.map { row in
      var updated = row as? [String: NSNumber] ?? [:]
      if changed, ownerChanged { updated[kCGWindowOwnerPID as String] = 44 }
      return updated as NSDictionary
    }
  }
  sources.spaceIDs = { _ in changed && !ownerChanged ? [53] : [52] }
  let topology: @MainActor () -> Spaces.Inventory = {
    changed = true
    return spaceInventory(displays: [30], groups: [spaceGroup(displayID: 30, spaceIDs: [52, 53])])
  }
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await InventoryQuery.spaces(forWindow: 31, using: sources, inventory: topology)
  }
  changed = false
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await InventoryQuery.displayOwner(.window(31), using: sources, inventory: topology)
  }
  changed = false
  let details = try await WindowDetailsQuery.query(
    31,
    fields: [.displayID, .spaceIDs],
    using: sources,
    inventory: topology
  )
  #expect(details.fields == ["displayID": .null, "spaceIDs": .spaceIDs([52])])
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

@Test func currentWindowRequiresExactlyOneVerifiedFocusedRow() throws {
  let focused = windowRow(31, onScreen: true, spaceIDs: nil)
  let other = windowRow(32, onScreen: true, spaceIDs: [53])
  let known = ServiceIPC.WindowList(windows: [focused], focusedWindowID: 31)
  #expect(try WindowQuery.current(in: known) == known)

  let unavailable: [ServiceIPC.WindowList] = [
    .init(windows: [], focusedWindowID: nil),
    .init(windows: [], focusedWindowID: 31),
    .init(windows: [focused], focusedWindowID: nil),
    .init(windows: [other], focusedWindowID: 31),
    .init(windows: [focused, other], focusedWindowID: 31),
    .init(windows: [focused, focused], focusedWindowID: 31),
  ]
  for inventory in unavailable {
    #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) { try WindowQuery.current(in: inventory) }
  }
}

@MainActor
@Test func currentWindowPropagatesAccessibilityRequired() async {
  let sources = WindowQuery.Sources(nativeRows: { _ in
    Issue.record("A focused query without AX trust must not read WindowServer rows")
    return []
  }, isAccessibilityTrusted: { false }, spaceIDs: { _ in nil })

  await #expect(throws: ServiceIPC.Failure.accessibilityRequired) {
    try await WindowQuery.current(using: sources)
  }
}

@MainActor
@Test(arguments: [31 as UInt32?, 32, nil])
func currentWindowRechecksFocusWithinTheSameApplication(updatedFocus: UInt32?) async throws {
  let pid: pid_t = 42
  let app = WindowQuery.FrontmostApplication(
    processIdentifier: pid, launchDate: Date(timeIntervalSince1970: 1), isTerminated: false,
  )
  var focus: UInt32? = 31
  var focusReads: [pid_t] = []
  let sources = WindowQuery.Sources(nativeRows: { options in
    #expect(options == [.optionOnScreenOnly, .excludeDesktopElements])
    return [31, 32].map { (id: UInt32) in
      [
        kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowOwnerName as String: "Example",
        kCGWindowLayer as String: 0, kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 100, height: 100)
          .dictionaryRepresentation,
      ]
    }
  }, isAccessibilityTrusted: { true }, spaceIDs: { id in
    #expect(id == 31)
    focus = updatedFocus
    return nil
  }, frontmostApplication: { app }, focusedID: { pid in
    focusReads.append(pid)
    return focus
  })

  if updatedFocus == 31 {
    let current = try await WindowQuery.current(using: sources)
    #expect(current.focusedWindowID == 31)
    #expect(current.windows.map(\.id) == [31])
  } else {
    await #expect(throws: ServiceIPC.Failure.queryCurrentUnavailable) {
      try await WindowQuery.current(using: sources)
    }
  }
  #expect(focusReads == [pid, pid])

  focus = 31
  focusReads = []
  let legacy = try await WindowQuery.list(.focused, using: sources)
  #expect(legacy.focusedWindowID == 31)
  #expect(legacy.windows.map(\.id) == [31])
  #expect(focusReads == [pid])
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

@MainActor
@Test func displayProjectionPreservesSelectionOrderAndVerifiedOwnership() async throws {
  let uuid = UUID()
  let displays: [Spaces.Display] = [
    .init(id: 30, uuid: uuid, frame: CGRect(x: -100, y: 0, width: 100, height: 200)),
    .init(id: 12, uuid: nil, frame: .zero),
  ]
  let topology = Spaces.Inventory(displays: displays, spaceGroups: [spaceGroup(displayID: 30, spaceIDs: [.max])])
  let list = try await InventoryProjectionQuery.project(
    .displays, fields: ["uuid", "id"], onlineDisplays: { displays }, inventory: {
      Issue.record("Display projections without native metadata must only read online displays")
      return topology
    },
  )
  #expect(list.rows == [["uuid": .string(uuid.uuidString), "id": .integer(30)], ["uuid": .null, "id": .integer(12)]])

  let bySpace = try await InventoryProjectionQuery.project(
    .displaysOnSpace(.max), fields: ["frame"], inventory: { topology },
  )
  #expect(bySpace.rows == [["frame": .frame(.init(x: -100, y: 0, width: 100, height: 200))]])
  let byWindow = try await InventoryProjectionQuery.project(
    .displaysOnWindow(31), fields: ["id"], inventory: { topology },
    windowDetailsSources: relationshipSources(spaceIDs: [.max]),
  )
  #expect(byWindow.rows == [["id": .integer(30)]])
  await #expect(throws: ServiceIPC.Failure.queryTargetNotFound) {
    try await InventoryProjectionQuery.project(.displaysOnSpace(99), fields: ["id"], inventory: { topology })
  }
  await #expect(throws: ServiceIPC.Failure.displayQueryFailed) {
    try await InventoryProjectionQuery.project(.displays, fields: ["id"], onlineDisplays: { nil })
  }
}

@MainActor
@Test(arguments: [
  ServiceIPC.InventoryListQuery.displays, .displaysOnSpace(52), .displaysOnWindow(31),
], [[], ["index"], ["hasFocus"], ["index", "hasFocus"]])
func displayProjectionSpaceIDsShareTheSelectionSnapshot(
  query: ServiceIPC.InventoryListQuery, otherFields: [String],
) async throws {
  let topology = spaceInventory(displays: [30, 12, 8], groups: [
    spaceGroup(displayID: 30, spaceIDs: [.max, 52, 7], currentSpaceID: 52),
    spaceGroup(displayID: 12, spaceIDs: []),
  ])
  let ordered = Spaces.OrderedInventory(inventory: topology, displayIDs: [12, 8, 30], spaceIDs: [.max, 52, 7])
  var reads: [String] = []
  let result = try await InventoryProjectionQuery.project(
    query, fields: ["id", "spaceIDs"] + otherFields,
    onlineDisplays: {
      Issue.record("The display row must come from the snapshot with its Space group")
      return nil
    }, inventory: {
      reads.append("inventory")
      return topology
    }, orderedInventory: {
      reads.append("ordered")
      return ordered
    }, currentInventory: {
      reads.append("current")
      return .init(inventory: topology, displayID: 30, spaceID: 52)
    }, relativeInventory: {
      reads.append("relative")
      return .init(ordered: ordered, displayID: 30, spaceID: 52)
    }, windowDetailsSources: relationshipSources(spaceIDs: [52]),
  )

  let source = switch otherFields {
  case ["index"]: "ordered"
  case ["hasFocus"]: "current"
  case ["index", "hasFocus"]: "relative"
  default: "inventory"
  }
  #expect(reads == [source])

  var expected: [[String: ServiceIPC.WindowDetails.Value]] = [
    ["id": .integer(30), "spaceIDs": .spaceIDs([.max, 52, 7])],
    ["id": .integer(12), "spaceIDs": .spaceIDs([])],
    ["id": .integer(8), "spaceIDs": .null],
  ]
  for (offset, index) in [3, 1, 2].enumerated() {
    if otherFields.contains("index") { expected[offset]["index"] = .integer(Int64(index)) }
    if otherFields.contains("hasFocus") { expected[offset]["hasFocus"] = .bool(offset == 0) }
  }
  #expect(result.rows == (query == .displays ? expected : [expected[0]]))
}

@MainActor
@Test func displayProjectionSpaceIDsRequireAnUnambiguousManagedGroup() async throws {
  let uuid = UUID()
  let otherUUID = UUID()
  let display = Spaces.Display(id: 30, uuid: uuid, frame: .zero)
  let other = Spaces.Display(id: 12, uuid: otherUUID, frame: .zero)
  let main: [[String: Any]] = [["Display Identifier": "Main", "Spaces": [["id64": 9, "type": 4]]]]
  let overlapping: [[String: Any]] = [
    ["Display Identifier": uuid.uuidString, "Spaces": [["id64": 9], ["id64": 8]]],
    ["Display Identifier": otherUUID.uuidString, "Spaces": [["id64": 8]]],
  ]
  let duplicateUUID = Spaces.Display(id: other.id, uuid: display.uuid, frame: other.frame)

  let cases: [([Spaces.Display], [[String: Any]]?, [ServiceIPC.WindowDetails.Value])] = [
    ([display], nil, [.null]),
    ([display], [], [.null]),
    ([display], main, [.spaceIDs([9])]),
    ([display, other], main, [.null, .null]),
    ([display, other], overlapping, [.null, .null]),
    ([display, duplicateUUID], overlapping, [.null, .null]),
  ]
  for (displays, rows, expected) in cases {
    let inventory = Spaces.Inventory(
      displays: displays,
      spaceGroups: Spaces.decodeSpaceGroups(rows, displays: displays)
    )
    let result = try await InventoryProjectionQuery.project(.displays, fields: ["spaceIDs"], inventory: { inventory })
    #expect(result.rows == expected.map { ["spaceIDs": $0] })
  }
}

@MainActor
@Test func spaceProjectionFlattensNativeGroupsAndPreservesUnsignedFields() async throws {
  let uuid = UUID()
  let displayUUID = UUID()
  let first = Spaces.SpaceGroup(
    displayIdentifier: displayUUID.uuidString, displayID: .max, displayUUID: displayUUID, spaces: [
      .init(id: .max, uuid: uuid, type: .max - 1, desktopNumber: 3, isFullscreen: false, isVisible: true),
      .init(id: 52, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil),
    ], currentSpaceID: .max,
  )
  let empty = spaceGroup(displayID: 12, spaceIDs: [])
  let last = Spaces.SpaceGroup(displayIdentifier: "Main", displayID: nil, displayUUID: nil, spaces: [
    .init(id: 10, uuid: nil, type: nil, desktopNumber: nil, isFullscreen: nil, isVisible: nil),
  ], currentSpaceID: nil)
  let topology = spaceInventory(displays: [.max, 12], groups: [first, empty, last])
  let list = try await InventoryProjectionQuery.project(
    .spaces, fields: ["id", "displayID", "currentSpaceID"], inventory: { topology },
  )
  #expect(list.rows == [
    ["id": .unsigned(.max), "displayID": .integer(Int64(UInt32.max)), "currentSpaceID": .unsigned(.max)],
    ["id": .unsigned(52), "displayID": .integer(Int64(UInt32.max)), "currentSpaceID": .unsigned(.max)],
    ["id": .unsigned(10), "displayID": .null, "currentSpaceID": .null],
  ])
  let byDisplay = try await InventoryProjectionQuery.project(
    .spacesOnDisplay(.max),
    fields: ["uuid", "type", "desktopNumber", "isFullscreen", "isVisible", "displayIdentifier", "displayUUID"],
    inventory: { topology },
  )
  #expect(byDisplay.rows == [
    [
      "uuid": .string(uuid.uuidString),
      "type": .unsigned(.max - 1),
      "desktopNumber": .integer(3),
      "isFullscreen": .bool(false),
      "isVisible": .bool(true),
      "displayIdentifier": .string(displayUUID.uuidString),
      "displayUUID": .string(displayUUID.uuidString)
    ],
    [
      "uuid": .null,
      "type": .null,
      "desktopNumber": .null,
      "isFullscreen": .null,
      "isVisible": .null,
      "displayIdentifier": .string(displayUUID.uuidString),
      "displayUUID": .string(displayUUID.uuidString)
    ],
  ])

  let byWindow = try await InventoryProjectionQuery.project(
    .spacesForWindow(31), fields: ["id"], inventory: { topology },
    windowDetailsSources: relationshipSources(spaceIDs: [10, .max]),
  )
  #expect(byWindow.rows == [["id": .unsigned(.max)], ["id": .unsigned(10)]])
  let emptySelection = try await InventoryProjectionQuery.project(
    .spacesOnDisplay(12), fields: ["id"], inventory: { topology },
  )
  #expect(emptySelection.rows.isEmpty)
}

@MainActor
@Test(arguments: [
  (ServiceIPC.InventoryListQuery.displays, [2, 1, nil] as [Int64?]),
  (.displaysOnSpace(52), [2]),
  (.displaysOnWindow(31), [2]),
  (.spaces, [1, 2, 3, 4]),
  (.spacesOnDisplay(12), [3, 4]),
  (.spacesForWindow(31), [2, 3]),
])
func inventoryProjectionsUseOneVerifiedSnapshotWithoutRenumbering(
  query: ServiceIPC.InventoryListQuery, indexes: [Int64?],
) async throws {
  let topology = spaceInventory(displays: [30, 12, 8], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52, 53]),
    spaceGroup(displayID: 12, spaceIDs: [61, 62]),
  ])
  let windowSources = relationshipSources(spaceIDs: query == .displaysOnWindow(31) ? [53] : [61, 53])
  func unexpectedCurrent() -> Spaces.CurrentInventory {
    Issue.record("A projection without hasFocus must not read current inventory")
    return .init(inventory: topology, displayID: nil, spaceID: nil)
  }
  func unexpectedRelative() -> Spaces.RelativeInventory {
    Issue.record("A projection without hasFocus must not read relative inventory")
    return .init(ordered: .init(inventory: topology, displayIDs: nil, spaceIDs: nil), displayID: nil, spaceID: nil)
  }

  let plain = try await InventoryProjectionQuery.project(
    query, fields: ["id"], onlineDisplays: { topology.displays }, inventory: { topology },
    orderedInventory: {
      Issue.record("A projection without index must not read ordered inventory")
      return .init(inventory: topology, displayIDs: nil, spaceIDs: nil)
    }, currentInventory: unexpectedCurrent, relativeInventory: unexpectedRelative, windowDetailsSources: windowSources,
  )
  try #require(plain.rows.count == indexes.count)

  let snapshots: [(Spaces.OrderedInventory, [Int64?])] = [
    (.init(inventory: topology, displayIDs: [12, 30], spaceIDs: [52, 53, 61, 62]), indexes),
    (.init(inventory: topology, displayIDs: nil, spaceIDs: nil), indexes.map { _ in nil }),
    (.init(inventory: topology, displayIDs: [12, 99], spaceIDs: [52, 61, 62]), indexes.map { _ in nil }),
  ]
  for (snapshot, expected) in snapshots {
    var reads = 0
    let projected = try await InventoryProjectionQuery.project(
      query, fields: ["id", "index"], onlineDisplays: {
        Issue.record("Indexed display rows must come from the ordered snapshot")
        return nil
      }, inventory: {
        Issue.record("Indexed inventory rows must come from the ordered snapshot")
        return topology
      }, orderedInventory: {
        reads += 1
        return snapshot
      }, currentInventory: unexpectedCurrent, relativeInventory: unexpectedRelative,
      windowDetailsSources: windowSources,
    )
    #expect(reads == 1)
    #expect(projected.rows == zip(plain.rows, expected).map { row, index in
      row.merging(["index": index.map(ServiceIPC.WindowDetails.Value.integer) ?? .null]) { _, value in value }
    })
  }
}

@MainActor
@Test(arguments: [
  (ServiceIPC.InventoryListQuery.displays, [true, false], [2, 1]),
  (.displaysOnSpace(61), [false], [1]),
  (.displaysOnWindow(31), [true], [2]),
  (.spaces, [false, true, false, false], [1, 2, 3, 4]),
  (.spacesOnDisplay(12), [false, false], [3, 4]),
  (.spacesForWindow(31), [true, false], [2, 3]),
], [false, true])
func inventoryProjectionsVerifyGlobalFocusOnOneSnapshot(
  selection: (ServiceIPC.InventoryListQuery, [Bool], [Int64]), includeIndex: Bool,
) async throws {
  let (query, focused, indexes) = selection
  let topology = spaceInventory(displays: [30, 12], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52, 53], currentSpaceID: 53),
    spaceGroup(displayID: 12, spaceIDs: [61, 62], currentSpaceID: 61),
  ])
  let windowSources = relationshipSources(spaceIDs: query == .displaysOnWindow(31) ? [53] : [61, 53])
  let fields = includeIndex ? ["hasFocus", "index"] : ["hasFocus"]
  let availability = includeIndex ? [(true, true), (false, true), (true, false)] : [(true, false), (false, false)]

  for (focusAvailable, orderAvailable) in availability {
    let displayID: UInt32? = focusAvailable ? 30 : nil
    let spaceID: UInt64? = focusAvailable ? 53 : nil
    let ordered = Spaces.OrderedInventory(
      inventory: topology, displayIDs: orderAvailable ? [12, 30] : nil,
      spaceIDs: orderAvailable ? [52, 53, 61, 62] : nil,
    )
    var currentReads = 0
    var relativeReads = 0
    let result = try await InventoryProjectionQuery.project(
      query, fields: fields, onlineDisplays: {
        Issue.record("Focused display rows must come from the focus snapshot")
        return nil
      }, inventory: {
        Issue.record("Focused inventory rows must come from the focus snapshot")
        return topology
      }, orderedInventory: {
        Issue.record("Focus and index must use the same snapshot")
        return ordered
      }, currentInventory: {
        currentReads += 1
        return .init(inventory: topology, displayID: displayID, spaceID: spaceID)
      }, relativeInventory: {
        relativeReads += 1
        return .init(ordered: ordered, displayID: displayID, spaceID: spaceID)
      }, windowDetailsSources: windowSources,
    )
    #expect(currentReads == (includeIndex ? 0 : 1))
    #expect(relativeReads == (includeIndex ? 1 : 0))
    #expect(result.rows == zip(focused, indexes).map { hasFocus, index in
      var row: [String: ServiceIPC.WindowDetails.Value] = ["hasFocus": focusAvailable ? .bool(hasFocus) : .null]
      if includeIndex { row["index"] = orderAvailable ? .integer(index) : .null }
      return row
    })
  }
}

@MainActor
@Test func windowProjectionUsesNativeScopesAndMembershipWithoutAccessibility() async throws {
  let topology = spaceInventory(displays: [30], groups: [spaceGroup(displayID: 30, spaceIDs: [.max, 52, 53])])
  let frame = CGRect(x: -100, y: 20, width: 90, height: 120)
  let nativeRows: [[String: Any]] = [UInt32.max, 31, 32].map { id in
    [
      kCGWindowNumber as String: id, kCGWindowOwnerPID as String: Int32.max, kCGWindowOwnerName as String: "Example",
      kCGWindowLayer as String: -1, kCGWindowBounds as String: frame.dictionaryRepresentation,
      kCGWindowIsOnscreen as String: id != UInt32.max,
    ]
  }
  var sources = WindowQuery.Sources(nativeRows: { options in
    #expect(options.contains(.excludeDesktopElements))
    return options.contains(.optionOnScreenOnly) ? Array(nativeRows.dropFirst()) : nativeRows
  }, isAccessibilityTrusted: {
    Issue.record("Window projections must not check AX trust")
    return false
  }, spaceIDs: { id in
    switch id {
    case UInt32.max: [.max]
    case 31: [52, .max]
    default: []
    }
  })
  let visible = try await InventoryProjectionQuery.project(
    .windows(all: false), fields: ["id", "spaceIDs"], windowSources: sources,
  )
  #expect(visible.rows == [
    ["id": .integer(31), "spaceIDs": .spaceIDs([52, .max])],
    ["id": .integer(32), "spaceIDs": .spaceIDs([])],
  ])
  let all = try await InventoryProjectionQuery.project(.windows(all: true), fields: ["id"], windowSources: sources)
  #expect(all.rows == [["id": .integer(Int64(UInt32.max))], ["id": .integer(31)], ["id": .integer(32)]])

  let byDisplay = try await InventoryProjectionQuery.project(
    .windowsOnDisplay(30), fields: ["id", "isOnScreen"], inventory: { topology }, windowSources: sources,
  )
  #expect(byDisplay.rows == [
    ["id": .integer(Int64(UInt32.max)), "isOnScreen": .bool(false)],
    ["id": .integer(31), "isOnScreen": .bool(true)],
  ])
  let bySpace = try await InventoryProjectionQuery.project(
    .windowsOnSpace(52), fields: ["pid", "app", "bundleID", "frame", "layer"],
    inventory: { topology }, windowSources: sources,
  )
  #expect(bySpace.rows == [
    [
      "pid": .integer(Int64(Int32.max)),
      "app": .string("Example"),
      "bundleID": .null,
      "frame": .frame(.init(x: -100, y: 20, width: 90, height: 120)),
      "layer": .integer(-1)
    ],
  ])
  let empty = try await InventoryProjectionQuery.project(
    .windowsOnSpace(53), fields: ["id"], inventory: { topology }, windowSources: sources,
  )
  #expect(empty.rows.isEmpty)

  sources.spaceIDs = { _ in nil }
  let unknown = try await InventoryProjectionQuery.project(
    .windows(all: true), fields: ["spaceIDs"], windowSources: sources,
  )
  #expect(unknown.rows == [["spaceIDs": .null], ["spaceIDs": .null], ["spaceIDs": .null]])
  await #expect(throws: ServiceIPC.Failure.queryMembershipUnavailable) {
    try await InventoryProjectionQuery.project(
      .windowsOnSpace(52), fields: ["id"], inventory: { topology }, windowSources: sources,
    )
  }
}

private func spaceGroup(displayID: UInt32, spaceIDs: [UInt64], currentSpaceID: UInt64? = nil) -> Spaces.SpaceGroup {
  .init(displayIdentifier: "display-\(displayID)", displayID: displayID, displayUUID: nil, spaces: spaceIDs.map { id in
    .init(
      id: id,
      uuid: nil,
      type: 0,
      desktopNumber: nil,
      isFullscreen: false,
      isVisible: currentSpaceID.map { $0 == id }
    )
  }, currentSpaceID: currentSpaceID)
}

private func spaceInventory(displays: [UInt32], groups: [Spaces.SpaceGroup]?) -> Spaces.Inventory {
  .init(displays: displays.map { .init(id: $0, uuid: nil, frame: .zero) }, spaceGroups: groups)
}

@MainActor
private func relationshipSources(spaceIDs: [UInt64]?) -> WindowDetailsQuery.Sources {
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

private func windowRow(_ id: UInt32, onScreen: Bool, spaceIDs: [UInt64]?) -> ServiceIPC.WindowList.Row {
  .init(
    id: id,
    pid: 42,
    app: "Example",
    bundleID: nil,
    layer: 0,
    isOnScreen: onScreen,
    frame: .init(x: 0, y: 0, width: 100, height: 100),
    spaceIDs: spaceIDs
  )
}
