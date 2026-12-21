import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
@testable import Spaces
import Testing

@Test func `ordered selectors use verified extrema without A current target`() throws {
  let inventory = spaceInventory(displays: [12, 30, 25, 60], groups: [
    spaceGroup(displayID: 30, spaceIDs: [52, 53, 54], currentSpaceID: 53),
  ])
  let snapshot = Spaces.OrderedInventory(inventory: inventory, displayIDs: [30, 25, 12], spaceIDs: [52, 53, 54])

  #expect(try InventoryQuery.displayOrdered(.first, in: snapshot).displays.map(\.id) == [30])
  #expect(try InventoryQuery.displayOrdered(.last, in: snapshot).displays.map(\.id) == [12])
  #expect(try InventoryQuery.spaceOrdered(.first, in: snapshot).groups.flatMap(\.spaces).map(\.id) == [52])
  #expect(try InventoryQuery.spaceOrdered(.last, in: snapshot).groups.flatMap(\.spaces).map(\.id) == [54])
}

@Test func `ordered display neighbors follow arrangement without wrapping`() throws {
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

@Test func `ordered space neighbors include fullscreen and cross displays without wrapping`() throws {
  let fullscreen = Spaces.Space(
    id: .max,
    uuid: UUID(),
    type: 4,
    desktopNumber: nil,
    isFullscreen: true,
    isVisible: false,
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
      isVisible: false,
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

@Test func `ordered selectors distinguish missing current from unavailable and empty order`() {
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
    spaceIDs: [],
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

@Test func `space selectors retain group metadata and distinguish known empty`() throws {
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
      spaces: [all.groups[0].spaces[0]],
    ),
  ])
  #expect(try InventoryQuery.spaces(.display(30), in: inventory).groups == [all.groups[0]])
  #expect(try InventoryQuery.spaces(.display(12), in: inventory).groups == [all.groups[1]])
}

@Test func `space selectors distinguish unknown targets from unverified membership`() {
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
@Test func `display owner by space distinguishes unknown from unverified ownership`() async throws {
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
    currentSpaceID: 53,
  )
  let uuid = UUID()
  let previous = Spaces.SpaceGroup(
    displayIdentifier: uuid.uuidString,
    displayID: 30,
    displayUUID: uuid,
    spaces: group.spaces,
    currentSpaceID: 53,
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
@Test func `spaces for window preserve native groups and order without unselected rows`() async throws {
  let first = spaceGroup(displayID: 30, spaceIDs: [54, 53, 52], currentSpaceID: 53)
  let second = spaceGroup(displayID: 12, spaceIDs: [62, 61], currentSpaceID: 61)
  let unrelated = spaceGroup(displayID: 25, spaceIDs: [70])
  let shared = Spaces.SpaceGroup(
    displayIdentifier: "Main",
    displayID: nil,
    displayUUID: nil,
    spaces: second.spaces,
    currentSpaceID: second.currentSpaceID,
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
      spaces: [all.groups[0].spaces[0], all.groups[0].spaces[2]],
    ),
    .init(
      displayIdentifier: "Main",
      displayID: nil,
      displayUUID: nil,
      currentSpaceID: 61,
      spaces: [all.groups[2].spaces[0]],
    ),
  ])
}

@MainActor
@Test func `window details share the initial membership read for display ID and space IDs`() async throws {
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
    inventory: inventory,
  )
  #expect(details.fields == ["spaceIDs": .spaceIDs([.max, 52, .max]), "displayID": .integer(Int64(UInt32.max))])
  #expect(membershipReads == 2)

  membershipReads = 0
  let displayOnly = try await WindowDetailsQuery.query(31, fields: [.displayID], using: sources, inventory: inventory)
  #expect(displayOnly.fields == ["displayID": .integer(Int64(UInt32.max))])
  #expect(membershipReads == 2)
}
