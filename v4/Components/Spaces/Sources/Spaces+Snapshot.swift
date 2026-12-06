import ColorSync
import CoreGraphics
import Darwin
import Foundation

public extension Spaces {
  struct Snapshot: Sendable {
    public let displayID: String
    public let orderedIDs: [UInt64]
    public let desktopIDs: [UInt64]
    public let currentIndex: Int

    public var currentID: UInt64 { orderedIDs[currentIndex] }

    init?(row: [String: Any]) {
      guard let displayID = row["Display Identifier"] as? String,
            let rows = row["Spaces"] as? [[String: Any]],
            let currentRow = row["Current Space"] as? [String: Any],
            let current = Self.id(in: currentRow) else { return nil }

      let orderedIDs = rows.compactMap { Self.id(in: $0) }
      guard orderedIDs.count == rows.count, Set(orderedIDs).count == orderedIDs.count,
            let index = orderedIDs.firstIndex(of: current) else { return nil }

      self.displayID = displayID
      self.orderedIDs = orderedIDs
      desktopIDs = rows.compactMap { row in
        guard (row["type"] as? NSNumber)?.intValue == 0 else { return nil }

        return Self.id(in: row)
      }
      currentIndex = index
    }

    private static func id(in row: [String: Any]) -> UInt64? {
      ((row["id64"] ?? row["ManagedSpaceID"]) as? NSNumber)?.uint64Value
    }

    public func adjacent(to direction: Direction, wrap: Bool = false) -> UInt64? {
      let index = currentIndex + (direction == .next ? 1 : -1)
      if orderedIDs.indices.contains(index) { return orderedIDs[index] }
      guard wrap, orderedIDs.count > 1 else { return nil }

      return direction == .next ? orderedIDs.first : orderedIDs.last
    }

    // Full-screen Spaces are not numbered desktops but still count as swipe steps.
    public func route(toDesktop number: Int) -> (id: UInt64, steps: Int)? {
      guard number > 0, number <= desktopIDs.count else { return nil }

      let id = desktopIDs[number - 1]
      guard let steps = distance(toSpace: id) else { return nil }

      return (id, steps)
    }

    public func distance(toSpace id: UInt64) -> Int? {
      orderedIDs.firstIndex(of: id).map { $0 - currentIndex }
    }
  }

  @MainActor
  static func snapshot(displayID: String? = nil) -> Snapshot? {
    guard let rows = managedDisplaySpaceRows() else { return nil }

    if displayID == nil, rows.count == 1 { return Snapshot(row: rows[0]) }
    guard let id = displayID ?? pointerDisplayID(),
          let row = rows.first(where: {
            ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(id) == .orderedSame
          }) else { return nil }

    return Snapshot(row: row)
  }

  @MainActor
  internal static func managedDisplaySpaceRows() -> [[String: Any]]? {
    typealias Connection = @convention(c) () -> Int32
    typealias ReadSpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    guard isSupported,
          let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL) else { return nil }

    defer { dlclose(library) }
    guard let connectionSymbol = dlsym(library, "SLSMainConnectionID"),
          let spacesSymbol = dlsym(library, "SLSCopyManagedDisplaySpaces") else { return nil }

    let connection = unsafeBitCast(connectionSymbol, to: Connection.self)()
    let read = unsafeBitCast(spacesSymbol, to: ReadSpaces.self)
    return read(connection)?.takeRetainedValue() as? [[String: Any]]
  }

  /// Returns a destination only when the window belongs to exactly one Space on the pointer's display.
  @MainActor
  static func destination(for window: CGWindowID, in snapshot: Snapshot) -> UInt64? {
    guard let ids = windowSpaceIDs(window), ids.count == 1, let id = ids.first,
          snapshot.orderedIDs.contains(id) else { return nil }

    return id
  }

  /// Unnumbered Space IDs, or nil when membership is unavailable on this OS.
  @MainActor
  static func windowSpaceIDs(_ window: CGWindowID) -> [UInt64]? {
    typealias Connection = @convention(c) () -> Int32
    typealias ReadMembership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    guard isSupported, window != 0,
          let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
    else { return nil }

    defer { dlclose(library) }
    guard let connectionSymbol = dlsym(library, "SLSMainConnectionID"),
          let membershipSymbol = dlsym(library, "SLSCopySpacesForWindows") else { return nil }

    let connection = unsafeBitCast(connectionSymbol, to: Connection.self)()
    let read = unsafeBitCast(membershipSymbol, to: ReadMembership.self)
    let membership = read(connection, 0x7, [NSNumber(value: window)] as CFArray)?.takeRetainedValue() as? [NSNumber]
    return membership.map { Set($0.map(\.uint64Value)).sorted() }
  }

  private static func pointerDisplayID() -> String? {
    guard let point = CGEvent(source: nil)?.location else { return nil }

    var display: CGDirectDisplayID = 0
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1,
          let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }

    return CFUUIDCreateString(nil, uuid) as String
  }
}
