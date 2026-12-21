import ColorSync
import CoreGraphics
import Darwin
import Foundation

public extension Spaces {
  struct Inventory: Sendable {
    /// Online displays from Core Graphics. Nil means the display query failed.
    public let displays: [Display]?
    /// Nil means Space membership is unavailable. An empty array is a successful empty read.
    public let spaceGroups: [SpaceGroup]?

    /// The managed-display reader does not report which Space has global focus.
    public var focusedSpaceID: UInt64? { nil }
  }

  struct CurrentInventory: Sendable {
    public let inventory: Inventory
    /// The online display with the globally active menu bar, when verified.
    public let displayID: UInt32?
    /// The globally active Space, when verified in the managed topology.
    public let spaceID: UInt64?
  }

  struct RelativeInventory: Sendable {
    public let ordered: OrderedInventory
    /// The online display with the globally active menu bar, when verified.
    public let displayID: UInt32?
    /// The globally active Space, when verified in the managed topology.
    public let spaceID: UInt64?
  }

  struct Display: Sendable {
    public let id: CGDirectDisplayID
    public let uuid: UUID?
    /// Bounds in Core Graphics global display coordinates.
    public let frame: CGRect
  }

  struct SpaceGroup: Sendable {
    /// The original SkyLight identifier: a display UUID or the logical "Main" group.
    public let displayIdentifier: String
    public let displayID: CGDirectDisplayID?
    public let displayUUID: UUID?
    /// Spaces in SkyLight's order for this group, including Spaces without windows.
    public let spaces: [Space]
    /// The Space visible in this group, if reported and present in `spaces`.
    public let currentSpaceID: UInt64?
  }

  struct Space: Sendable {
    public let id: UInt64
    public let uuid: UUID?
    /// The raw SkyLight type, when reported.
    public let type: UInt64?
    /// One-based desktop number within the group; nil for other types or uncertain numbering.
    public let desktopNumber: Int?
    /// Nil when the Space's type does not establish its fullscreen status.
    public let isFullscreen: Bool?
    /// Visibility in this group; nil when the group's current Space is unknown.
    public let isVisible: Bool?
  }

  /// Reads online displays and, on supported systems, their managed Space groups.
  @MainActor
  static func inventory() -> Inventory {
    let displays = onlineDisplays()
    return Inventory(displays: displays, spaceGroups: decodeSpaceGroups(managedDisplaySpaceRows(), displays: displays))
  }

  /// Reads the inventory bracketed by independent observations of the global display and Space.
  @MainActor
  static func currentInventory() -> CurrentInventory {
    withActiveInventorySignals { readDisplayIdentifier, readSpaceID in
      currentInventory(readDisplayIdentifier: readDisplayIdentifier, readSpaceID: readSpaceID, readInventory: inventory)
    }
  }

  /// Reads active displays in Core Graphics order with a verified menu-bar display.
  @MainActor
  static func currentActiveDisplays() -> CurrentInventory {
    withActiveInventorySignals { readDisplayIdentifier, _ in
      currentInventory(readDisplayIdentifier: readDisplayIdentifier, readSpaceID: { nil }, readInventory: {
        Inventory(displays: readDisplays(CGGetActiveDisplayList), spaceGroups: nil)
      })
    }
  }

  /// Reads the ordered inventory bracketed by independent observations of the global display and Space.
  @MainActor
  static func relativeInventory() -> RelativeInventory {
    withActiveInventorySignals { readDisplayIdentifier, readSpaceID in
      relativeInventory(
        readDisplayIdentifier: readDisplayIdentifier,
        readSpaceID: readSpaceID,
        readOrderedInventory: orderedInventory,
      )
    }
  }

  @MainActor
  private static func withActiveInventorySignals<Result>(
    _ read: (_ readDisplayIdentifier: () -> String?, _ readSpaceID: () -> UInt64?) -> Result,
  ) -> Result {
    typealias Connection = @convention(c) () -> Int32
    typealias CopyActiveDisplay = @convention(c) (Int32) -> Unmanaged<CFString>?
    typealias GetActiveSpace = @convention(c) (Int32) -> UInt64
    guard isSupported,
          let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
    else { return read({ nil }, { nil }) }

    defer { dlclose(library) }
    guard let connectionSymbol = dlsym(library, "SLSMainConnectionID") else {
      return read({ nil }, { nil })
    }

    let connection = unsafeBitCast(connectionSymbol, to: Connection.self)()
    let copyDisplay = dlsym(library, "SLSCopyActiveMenuBarDisplayIdentifier").map {
      unsafeBitCast($0, to: CopyActiveDisplay.self)
    }
    let getSpace = dlsym(library, "SLSGetActiveSpace").map {
      unsafeBitCast($0, to: GetActiveSpace.self)
    }
    return read(
      {
        guard let identifier = copyDisplay?(connection)?.takeRetainedValue() else { return nil }

        return identifier as String
      },
      { getSpace?(connection) },
    )
  }

  internal static func currentInventory(
    readDisplayIdentifier: () -> String?,
    readSpaceID: () -> UInt64?,
    readInventory: () -> Inventory,
  ) -> CurrentInventory {
    activeInventory(
      readDisplayIdentifier: readDisplayIdentifier, readSpaceID: readSpaceID,
      readTopology: readInventory, inventoryAt: \.self, make: CurrentInventory.init,
    )
  }

  internal static func relativeInventory(
    readDisplayIdentifier: () -> String?,
    readSpaceID: () -> UInt64?,
    readOrderedInventory: () -> OrderedInventory,
  ) -> RelativeInventory {
    activeInventory(
      readDisplayIdentifier: readDisplayIdentifier, readSpaceID: readSpaceID,
      readTopology: readOrderedInventory, inventoryAt: \.inventory, make: RelativeInventory.init,
    )
  }

  private static func activeInventory<Topology, Result>(
    readDisplayIdentifier: () -> String?,
    readSpaceID: () -> UInt64?,
    readTopology: () -> Topology,
    inventoryAt inventoryPath: KeyPath<Topology, Inventory>,
    make: (Topology, UInt32?, UInt64?) -> Result,
  ) -> Result {
    let displayBefore = validUUID(readDisplayIdentifier())
    let spaceBefore = readSpaceID()
    let topology = readTopology()
    let spaceAfter = readSpaceID()
    let displayAfter = validUUID(readDisplayIdentifier())
    let inventory = topology[keyPath: inventoryPath]

    var displayID: UInt32?
    if let displayBefore, displayBefore == displayAfter {
      let matches = inventory.displays?.filter { $0.uuid == displayBefore }
      if matches?.count == 1 { displayID = matches?.first?.id }
    }

    var spaceID: UInt64?
    if let spaceBefore, spaceBefore != 0, spaceBefore == spaceAfter {
      let groups = inventory.spaceGroups?.filter { group in group.spaces.contains { $0.id == spaceBefore } }
      if groups?.count == 1, groups?.first?.currentSpaceID == spaceBefore { spaceID = spaceBefore }
    }

    return make(topology, displayID, spaceID)
  }

  /// Reads online displays without querying managed Space data.
  @MainActor
  static func onlineDisplays() -> [Display]? {
    readDisplays(CGGetOnlineDisplayList)
  }

  private static func readDisplays(
    _ read: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError,
  ) -> [Display]? {
    var count: UInt32 = 0
    guard read(0, nil, &count) == .success else { return nil }
    guard count > 0 else { return [] }

    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard read(count, &ids, &count) == .success,
          count <= ids.count else { return nil }

    return ids.prefix(Int(count)).compactMap { id in
      guard id != 0 else { return nil }

      let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
      return Display(
        id: id,
        uuid: uuid.flatMap { validUUID(CFUUIDCreateString(nil, $0) as String) },
        frame: CGDisplayBounds(id),
      )
    }
  }

  internal static func decodeSpaceGroups(_ rows: [[String: Any]]?, displays: [Display]?) -> [SpaceGroup]? {
    guard let rows else { return nil }

    var identifiers = Set<String>()
    var groups: [SpaceGroup] = []
    for row in rows {
      guard let identifier = row["Display Identifier"] as? String,
            identifiers.insert(identifier.lowercased()).inserted,
            let spaceRows = row["Spaces"] as? [[String: Any]] else { return nil }

      let uuid = validUUID(identifier)
      let display: Display?
      if let uuid {
        let matches = displays?.filter { $0.uuid == uuid }
        display = matches?.count == 1 ? matches?.first : nil
      } else {
        guard identifier == "Main" else { return nil }

        // "Main" can describe a shared group, so only link it to hardware when unambiguous.
        display = rows.count == 1 && displays?.count == 1 ? displays?.first : nil
      }

      let ids = spaceRows.compactMap(spaceID)
      let uniqueIDs = Set(ids)
      guard ids.count == spaceRows.count, uniqueIDs.count == ids.count else { return nil }

      let currentSpaceID = (row["Current Space"] as? [String: Any]).flatMap(spaceID).flatMap {
        uniqueIDs.contains($0) ? $0 : nil
      }
      let spaces = decodeSpaces(spaceRows, ids: ids, currentSpaceID: currentSpaceID)
      groups.append(SpaceGroup(
        displayIdentifier: identifier,
        displayID: display?.id,
        displayUUID: uuid ?? display?.uuid,
        spaces: spaces,
        currentSpaceID: currentSpaceID,
      ))
    }
    return groups
  }

  private static func decodeSpaces(
    _ spaceRows: [[String: Any]], ids: [UInt64], currentSpaceID: UInt64?,
  ) -> [Space] {
    var desktopCount: Int? = 0
    var spaces: [Space] = []
    for (id, spaceRow) in zip(ids, spaceRows) {
      let type = unsignedInteger(spaceRow["type"])
      if type == nil { desktopCount = nil }
      if type == 0 { desktopCount = desktopCount.map { $0 + 1 } }
      let isFullscreen: Bool? = switch type {
      case 0: false
      case 4: true
      default: nil
      }
      spaces.append(Space(
        id: id,
        uuid: validUUID(spaceRow["uuid"]),
        type: type,
        desktopNumber: type == 0 ? desktopCount : nil,
        isFullscreen: isFullscreen,
        isVisible: currentSpaceID.map { $0 == id },
      ))
    }

    return spaces
  }

  private static func spaceID(_ row: [String: Any]) -> UInt64? {
    let primary = unsignedInteger(row["id64"])
    let alternate = unsignedInteger(row["ManagedSpaceID"])
    guard row["id64"] == nil || primary != nil,
          row["ManagedSpaceID"] == nil || alternate != nil,
          let id = primary ?? alternate, id != 0,
          alternate == nil || alternate == id else { return nil }

    return id
  }

  private static func unsignedInteger(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }

    return UInt64(number.stringValue)
  }

  internal static func validUUID(_ value: Any?) -> UUID? {
    guard let string = value as? String, let uuid = UUID(uuidString: string),
          uuid != UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) else { return nil }

    return uuid
  }
}
