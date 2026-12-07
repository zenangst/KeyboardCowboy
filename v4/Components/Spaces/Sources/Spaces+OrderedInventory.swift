import CoreGraphics
import Darwin
import Foundation

public extension Spaces {
  struct OrderedInventory: Sendable {
    public let inventory: Inventory
    /// Online CG IDs in SkyLight's managed-display arrangement order. Mirror followers may be omitted.
    /// Nil means the order could not be verified; an empty array is a verified empty order.
    public let displayIDs: [UInt32]?
    /// Raw IDs in Mission Control order, including fullscreen Spaces.
    /// Nil means the order could not be verified; an empty array is a verified empty order.
    public let spaceIDs: [UInt64]?
  }

  /// Reads the inventory and independently verifies the two native orders on macOS 27.
  @MainActor
  static func orderedInventory() -> OrderedInventory {
    guard isSupported else {
      return OrderedInventory(inventory: inventory(), displayIDs: nil, spaceIDs: nil)
    }

    let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
    defer { if let library { dlclose(library) } }

    // yabai's default arrangement uses this CFArray of CFString UUIDs without sorting.
    // See src/misc/extern.h and display_manager_display_id_arrangement in src/display_manager.c.
    typealias Connection = @convention(c) () -> Int32
    typealias CopyDisplays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    let connection = library.flatMap { dlsym($0, "SLSMainConnectionID") }.map {
      unsafeBitCast($0, to: Connection.self)()
    }
    let copyDisplays = library.flatMap { dlsym($0, "SLSCopyManagedDisplays") }.map {
      unsafeBitCast($0, to: CopyDisplays.self)
    }
    return orderedInventory(
      readDisplayIdentifiers: {
        guard let connection, connection != 0 else { return nil }

        return copyDisplays?(connection)?.takeRetainedValue() as? [String]
      },
      readOnlineDisplayIdentities: onlineDisplayIdentities,
      readSpaceRows: managedDisplaySpaceRows,
      readInventory: inventory,
    )
  }

  internal static func orderedInventory(
    readDisplayIdentifiers: () -> [String]?,
    readOnlineDisplayIdentities: () -> [UInt32: OnlineDisplayIdentity]?,
    readSpaceRows: () -> [[String: Any]]?,
    readInventory: () -> Inventory,
  ) -> OrderedInventory {
    let displaysBefore = displayUUIDs(readDisplayIdentifiers())
    let onlineBefore = readOnlineDisplayIdentities()
    let spacesBefore = decodeSpaceGroups(readSpaceRows(), displays: nil)
    let inventory = readInventory()
    let spacesAfter = decodeSpaceGroups(readSpaceRows(), displays: nil)
    let onlineAfter = readOnlineDisplayIdentities()
    let displaysAfter = displayUUIDs(readDisplayIdentifiers())

    var displayIDs: [UInt32]?
    if let displaysBefore, displaysBefore == displaysAfter,
       let onlineBefore, onlineBefore == onlineAfter,
       let displays = inventory.displays, matchesInventory(onlineBefore, displays: displays) {
      displayIDs = orderedDisplayIDs(displaysBefore, online: onlineBefore)
    }

    var spaceIDs: [UInt64]?
    if let groups = inventory.spaceGroups, let spacesBefore, let spacesAfter,
       sameSpaceOrder(groups, spacesBefore), sameSpaceOrder(groups, spacesAfter) {
      // Like yabai's space_manager_mission_control_index, walk the native groups and
      // their Spaces in array order. Desktop numbering is local to each group.
      let ids = groups.flatMap { $0.spaces.map(\.id) }
      if !ids.contains(0), Set(ids).count == ids.count {
        spaceIDs = ids
      }
    }
    return OrderedInventory(inventory: inventory, displayIDs: displayIDs, spaceIDs: spaceIDs)
  }

  internal struct OnlineDisplayIdentity: Equatable {
    let uuid: UUID?
    let mirrorsDisplayID: UInt32?
  }

  @MainActor
  private static func onlineDisplayIdentities() -> [UInt32: OnlineDisplayIdentity]? {
    guard let displays = onlineDisplays() else { return nil }

    var identities: [UInt32: OnlineDisplayIdentity] = [:]
    for display in displays {
      let primary = CGDisplayMirrorsDisplay(display.id)
      let identity = OnlineDisplayIdentity(uuid: display.uuid,
                                           mirrorsDisplayID: primary == kCGNullDirectDisplay ? nil : primary)
      guard identities.updateValue(identity, forKey: display.id) == nil else { return nil }
    }
    return identities
  }

  private static func matchesInventory(_ online: [UInt32: OnlineDisplayIdentity], displays: [Display]) -> Bool {
    guard displays.count == online.count, Set(displays.map(\.id)).count == displays.count else { return false }

    return displays.allSatisfy { display in
      guard display.id != 0, let identity = online[display.id] else { return false }

      return display.uuid == identity.uuid
    }
  }

  private static func displayUUIDs(_ identifiers: [String]?) -> [UUID]? {
    guard let identifiers else { return nil }

    let uuids = identifiers.compactMap(validUUID)
    guard uuids.count == identifiers.count, Set(uuids).count == uuids.count else { return nil }

    return uuids
  }

  private static func orderedDisplayIDs(_ uuids: [UUID], online: [UInt32: OnlineDisplayIdentity]) -> [UInt32]? {
    var ids: [UInt32] = []
    for uuid in uuids {
      let matches = online.filter { $0.value.uuid == uuid }
      guard matches.count == 1, let id = matches.first?.key else { return nil }

      ids.append(id)
    }

    let seen = Set(ids)
    for (id, identity) in online {
      if let primary = identity.mirrorsDisplayID {
        // Core Graphics identifies secondary mirror displays by their online primary.
        guard let primaryIdentity = online[primary], primaryIdentity.mirrorsDisplayID == nil else { return nil }
      } else {
        guard seen.contains(id) else { return nil }
      }
    }
    return ids
  }

  private static func sameSpaceOrder(_ groups: [SpaceGroup], _ other: [SpaceGroup]) -> Bool {
    groups.elementsEqual(other) { group, otherGroup in
      group.displayIdentifier.caseInsensitiveCompare(otherGroup.displayIdentifier) == .orderedSame
        && group.spaces.elementsEqual(otherGroup.spaces, by: { $0.id == $1.id })
    }
  }
}
