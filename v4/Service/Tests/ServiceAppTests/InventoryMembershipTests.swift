import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
@testable import Spaces
import Testing

@MainActor
@Test func `display owner by window requires every space to resolve to one online display`() async throws {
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
    currentSpaceID: nil,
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
@Test func `reverse window queries reject incomplete or ambiguous membership`() async throws {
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
@Test func `reverse window queries distinguish missing windows and empty membership`() async throws {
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
    inventory: inventory,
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
func `reverse queries reject window changes across topology read`(ownerChanged: Bool) async throws {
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
    inventory: topology,
  )
  #expect(details.fields == ["displayID": .null, "spaceIDs": .spaceIDs([52])])
}

@Test func `window selectors use reported membership and preserve inventory order and focus`() throws {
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

@Test func `window selectors distinguish unknown I ds from unverified membership`() throws {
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

@Test func `current window requires exactly one verified focused row`() throws {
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
@Test func `current window propagates accessibility required`() async {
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
func `current window rechecks focus within the same application`(updatedFocus: UInt32?) async throws {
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

@Test func `empty display group does not depend on unrelated window membership`() throws {
  let topology = spaceInventory(displays: [30], groups: [spaceGroup(displayID: 30, spaceIDs: [])])
  let target = try WindowQuery.membershipTarget(for: .display(30), in: topology)
  let unknown = windowRow(31, onScreen: true, spaceIDs: nil)
  #expect(try WindowQuery.windows(in: .init(windows: [unknown], focusedWindowID: 31), matching: target.spaceIDs) ==
    .init(windows: [], focusedWindowID: nil))
}

@Test func `window membership target ignores presentation changes but detects ownership changes`() throws {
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
