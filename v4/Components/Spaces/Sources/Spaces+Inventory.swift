import ColorSync
import CoreGraphics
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

  /// Reads online displays without querying managed Space data.
  @MainActor
  static func onlineDisplays() -> [Display]? {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
    guard count > 0 else { return [] }

    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success,
          count <= ids.count else { return nil }

    return ids.prefix(Int(count)).compactMap { id in
      guard id != 0 else { return nil }
      let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
      return Display(id: id, uuid: uuid.flatMap { validUUID(CFUUIDCreateString(nil, $0) as String) },
                     frame: CGDisplayBounds(id))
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
      var desktopCount: Int? = 0
      var spaces: [Space] = []
      for (id, spaceRow) in zip(ids, spaceRows) {
        let type = unsignedInteger(spaceRow["type"])
        if type == nil { desktopCount = nil }
        if type == 0 { desktopCount = desktopCount.map { $0 + 1 } }
        let isFullscreen: Bool?
        switch type {
        case 0: isFullscreen = false
        case 4: isFullscreen = true
        default: isFullscreen = nil
        }
        spaces.append(Space(id: id, uuid: validUUID(spaceRow["uuid"]), type: type,
                            desktopNumber: type == 0 ? desktopCount : nil,
                            isFullscreen: isFullscreen, isVisible: currentSpaceID.map { $0 == id }))
      }

      groups.append(SpaceGroup(displayIdentifier: identifier, displayID: display?.id, displayUUID: uuid ?? display?.uuid,
                               spaces: spaces, currentSpaceID: currentSpaceID))
    }
    return groups
  }

  private static func spaceID(_ row: [String: Any]) -> UInt64? {
    let primary = unsignedInteger(row["id64"])
    let alternate = unsignedInteger(row["ManagedSpaceID"])
    guard (row["id64"] == nil || primary != nil),
          (row["ManagedSpaceID"] == nil || alternate != nil),
          let id = primary ?? alternate, id != 0,
          alternate == nil || alternate == id else { return nil }
    return id
  }

  private static func unsignedInteger(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return UInt64(number.stringValue)
  }

  private static func validUUID(_ value: Any?) -> UUID? {
    guard let string = value as? String, let uuid = UUID(uuidString: string),
          uuid != UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) else { return nil }
    return uuid
  }
}
