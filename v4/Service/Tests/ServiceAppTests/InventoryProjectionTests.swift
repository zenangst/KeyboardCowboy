import CoreGraphics
import Foundation
@testable import ServiceApp
import ServiceIPC
@testable import Spaces
import Testing

@MainActor
@Test func `display projection preserves selection order and verified ownership`() async throws {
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
func `display projection space I ds share the selection snapshot`(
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
@Test func `display projection space I ds require an unambiguous managed group`() async throws {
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

  struct Projection {
    let displays: [Spaces.Display]
    let rows: [[String: Any]]?
    let expected: [ServiceIPC.WindowDetails.Value]
  }
  let cases: [Projection] = [
    .init(displays: [display], rows: nil, expected: [.null]),
    .init(displays: [display], rows: [], expected: [.null]),
    .init(displays: [display], rows: main, expected: [.spaceIDs([9])]),
    .init(displays: [display, other], rows: main, expected: [.null, .null]),
    .init(displays: [display, other], rows: overlapping, expected: [.null, .null]),
    .init(displays: [display, duplicateUUID], rows: overlapping, expected: [.null, .null]),
  ]
  for projection in cases {
    let displays = projection.displays
    let inventory = Spaces.Inventory(
      displays: displays,
      spaceGroups: Spaces.decodeSpaceGroups(projection.rows, displays: displays),
    )
    let result = try await InventoryProjectionQuery.project(.displays, fields: ["spaceIDs"], inventory: { inventory })
    #expect(result.rows == projection.expected.map { ["spaceIDs": $0] })
  }
}

@MainActor
@Test func `space projection flattens native groups and preserves unsigned fields`() async throws {
  let topology = try await spaceProjectionTopology()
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

@MainActor private func spaceProjectionTopology() async throws -> Spaces.Inventory {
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
      "displayUUID": .string(displayUUID.uuidString),
    ],
    [
      "uuid": .null,
      "type": .null,
      "desktopNumber": .null,
      "isFullscreen": .null,
      "isVisible": .null,
      "displayIdentifier": .string(displayUUID.uuidString),
      "displayUUID": .string(displayUUID.uuidString),
    ],
  ])
  return topology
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
func `inventory projections use one verified snapshot without renumbering`(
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

struct InventoryFocusCase: Sendable {
  let query: ServiceIPC.InventoryListQuery
  let focused: [Bool]
  let indexes: [Int64]
}

@MainActor
@Test(arguments: [
  InventoryFocusCase(query: ServiceIPC.InventoryListQuery.displays, focused: [true, false], indexes: [2, 1]),
  InventoryFocusCase(query: .displaysOnSpace(61), focused: [false], indexes: [1]),
  InventoryFocusCase(query: .displaysOnWindow(31), focused: [true], indexes: [2]),
  InventoryFocusCase(query: .spaces, focused: [false, true, false, false], indexes: [1, 2, 3, 4]),
  InventoryFocusCase(query: .spacesOnDisplay(12), focused: [false, false], indexes: [3, 4]),
  InventoryFocusCase(query: .spacesForWindow(31), focused: [true, false], indexes: [2, 3]),
], [false, true])
func `inventory projections verify global focus on one snapshot`(
  selection: InventoryFocusCase, includeIndex: Bool,
) async throws {
  let query = selection.query
  let focused = selection.focused
  let indexes = selection.indexes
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
@Test func `window projection uses native scopes and membership without accessibility`() async throws {
  let topology = spaceInventory(displays: [30], groups: [spaceGroup(displayID: 30, spaceIDs: [.max, 52, 53])])
  let frame = CGRect(x: -100, y: 20, width: 90, height: 120)
  var sources = try await windowProjectionSources(frame: frame)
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
      "layer": .integer(-1),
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

@MainActor private func windowProjectionSources(
  frame: CGRect,
) async throws -> WindowQuery.Sources {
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
  return sources
}
