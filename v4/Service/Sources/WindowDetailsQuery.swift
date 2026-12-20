import AccessibilitySystem
import AppKit
import ApplicationServices
import ServiceIPC
import Spaces

@MainActor
enum WindowDetailsQuery {
  typealias Field = ServiceIPC.WindowField
  typealias Value = ServiceIPC.WindowDetails.Value

  struct Application {
    let launchDate: Date?
    let bundleID: String?
    let isHidden: Bool?
  }

  struct Membership: Equatable {
    let ownerPID: pid_t
    let spaceIDs: Set<UInt64>
  }

  @MainActor
  struct Sources {
    var nativeRows: (CGWindowID) -> [NSDictionary]?
    var application: @MainActor (pid_t, Set<Field>) -> Application?
    var isAccessibilityTrusted: () -> Bool
    var accessibilityValues: @MainActor (CGWindowID, pid_t, Date, Set<Field>, ContinuousClock.Instant) async
      -> [Field: Value]?
    var spaceIDs: @MainActor (CGWindowID) -> [UInt64]?
    var axWorker = WindowDetailsAXWorker()

    static let live = Self(
      nativeRows: WindowDetailsQuery.nativeRows,
      application: WindowDetailsQuery.application,
      isAccessibilityTrusted: AXIsProcessTrusted,
      accessibilityValues: WindowDetailsQuery.accessibilityValues,
      spaceIDs: Spaces.windowSpaceIDs,
    )
  }

  private static let accessibility = AccessibilitySystem.Client()

  static func query(
    _ id: CGWindowID, fields: [Field], using sources: Sources = .live,
    inventory: @MainActor () -> Spaces.Inventory = Spaces.inventory,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.WindowDetails {
    guard id != kCGNullWindowID else { throw .queryTargetNotFound }

    let row = try nativeRow(id, in: sources.nativeRows(id))
    let requested = Set(fields)
    let axFields = requested.intersection([.role, .subrole, .isMinimized, .title, .canMove, .canResize])
    let readAX = !axFields.isEmpty && sources.isAccessibilityTrusted()
    let readApplication = readAX || requested.contains(.bundleID) || requested.contains(.isAppHidden)
    let readDisplay = requested.contains(.displayID)
    let pid = readApplication || requested.contains(.pid) || readDisplay ? ownerPID(of: row) : nil
    let app = readApplication ? pid.flatMap { sources.application($0, requested) } : nil
    let spaceIDs = requested.contains(.spaceIDs) || (readDisplay && pid != nil) ? sources.spaceIDs(id) : nil

    var values: [String: Value] = [:]
    for field in requested {
      let value: Value
      switch field {
      case .id: value = .integer(Int64(id))
      case .pid:
        guard let pid else { throw .windowQueryFailed }

        value = .integer(Int64(pid))
      case .app:
        guard let name = row[kCGWindowOwnerName] as? String else { throw .windowQueryFailed }

        value = .string(name)
      case .bundleID: value = app?.bundleID.map(Value.string) ?? .null
      case .frame:
        guard let frame = WindowQuery.frame(from: row[kCGWindowBounds], requiringNonnegativeDimensions: true)
        else { throw .windowQueryFailed }

        value = .frame(frame)
      case .layer:
        guard let layer = row[kCGWindowLayer] as? Int64 else { throw .windowQueryFailed }

        value = .integer(layer)
      case .isOnScreen: value = .bool(row[kCGWindowIsOnscreen] as? Bool == true)
      case .spaceIDs: value = spaceIDs.map(Value.spaceIDs) ?? .null
      case .displayID:
        if let pid, let spaceIDs, let display = try? InventoryQuery.displayOwner(
          forWindow: id, using: sources, inventory: inventory,
          initialMembership: .init(ownerPID: pid, spaceIDs: Set(spaceIDs)),
        ) {
          value = .integer(Int64(display.id))
        } else {
          value = .null
        }
      case .alpha: value = alpha(in: row).map(Value.number) ?? .null
      case .isAppHidden: value = app?.isHidden.map(Value.bool) ?? .null
      case .isMinimized, .role, .subrole, .title, .canMove, .canResize: value = .null
      }
      values[field.rawValue] = value
    }

    if readAX, let pid, let date = app?.launchDate {
      let enriched = await sources.axWorker.read { deadline in
        await sources.accessibilityValues(id, pid, date, axFields, deadline)
      }
      // Keep the original native snapshot, but discard AX values if the owner
      // or native window no longer matches after the transaction suspended.
      if let enriched, let current = try? nativeRow(id, in: sources.nativeRows(id)),
         ownerPID(of: current) == pid, sources.application(pid, [])?.launchDate == date,
         sources.isAccessibilityTrusted() {
        for field in axFields {
          if let value = enriched[field] { values[field.rawValue] = value }
        }
      }
    }
    return .init(id: id, fields: values)
  }

  static func membership(_ id: CGWindowID, using sources: Sources) throws(ServiceIPC.Failure) -> Membership {
    guard id != kCGNullWindowID else { throw .queryTargetNotFound }

    let row = try nativeRow(id, in: sources.nativeRows(id))
    guard let pid = ownerPID(of: row) else { throw .windowQueryFailed }
    guard let ids = sources.spaceIDs(id) else { throw .queryMembershipUnavailable }

    return .init(ownerPID: pid, spaceIDs: Set(ids))
  }

  private nonisolated static func nativeRows(_ id: CGWindowID) -> [NSDictionary]? {
    // Quartz takes pointer-sized window IDs in a CFArray with no object callbacks.
    var rawID = UnsafeRawPointer(bitPattern: UInt(id))
    guard let ids = CFArrayCreate(nil, &rawID, 1, nil) else { return nil }

    // Quartz supplies a fixed dictionary; only look up explicitly requested
    // keys and the ID/PID needed to establish identity.
    return CGWindowListCreateDescriptionFromArray(ids) as? [NSDictionary]
  }

  private nonisolated static func nativeRow(
    _ id: CGWindowID, in rows: [NSDictionary]?,
  ) throws(ServiceIPC.Failure) -> NSDictionary {
    guard let rows else { throw .windowQueryFailed }

    let matches = rows.filter { $0[kCGWindowNumber] as? CGWindowID == id }
    guard let match = matches.first else { throw .queryTargetNotFound }
    guard matches.count == 1 else { throw .queryMembershipUnavailable }

    return match
  }

  private nonisolated static func ownerPID(of row: NSDictionary) -> pid_t? {
    guard let pid = row[kCGWindowOwnerPID] as? pid_t, pid > 0 else { return nil }

    return pid
  }

  private static func alpha(in row: NSDictionary) -> Double? {
    guard let number = row[kCGWindowAlpha] as? NSNumber,
          CFGetTypeID(number) == CFNumberGetTypeID(),
          number.doubleValue.isFinite, (0 ... 1).contains(number.doubleValue)
    else { return nil }

    return number.doubleValue
  }

  private static func application(_ pid: pid_t, fields: Set<Field>) -> Application? {
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }

    let date = app.launchDate
    let bundleID = fields.contains(.bundleID) ? app.bundleIdentifier : nil
    let hidden = fields.contains(.isAppHidden) ? app.isHidden : nil
    guard !app.isTerminated else { return nil }

    return .init(launchDate: date, bundleID: bundleID, isHidden: hidden)
  }

  private static func accessibilityValues(
    _ id: CGWindowID, pid: pid_t, launchDate: Date, fields: Set<Field>, deadline: ContinuousClock.Instant,
  ) async -> [Field: Value]? {
    return try? await accessibility.withApplication(processIdentifier: pid) { session -> [Field: Value]? in
      guard ContinuousClock.now < deadline, AXIsProcessTrusted(),
            let app = NSRunningApplication(processIdentifier: pid),
            !app.isTerminated, app.launchDate == launchDate
      else { return nil }

      var match: AccessibilitySystem.Element?
      for window in try session.windows(limit: 128) {
        guard ContinuousClock.now < deadline else { return nil }
        guard try session.windowIDCandidate(for: window) == id else { continue }
        guard match == nil else { return nil }

        match = window
      }
      guard let match else { return nil }

      return try verifiedAccessibilityValues(fields, verify: {
        guard ContinuousClock.now < deadline, !app.isTerminated,
              try session.processIdentifier(of: match) == pid,
              try session.windowIDCandidate(for: match) == id,
              let current = try? nativeRow(id, in: nativeRows(id)), ownerPID(of: current) == pid,
              let running = NSRunningApplication(processIdentifier: pid),
              !running.isTerminated, running.launchDate == launchDate, AXIsProcessTrusted()
        else { return false }

        return ContinuousClock.now < deadline
      }, read: { field in
        guard ContinuousClock.now < deadline else { return nil }

        return switch field {
        case .role: (try? session.read(.role, of: match)).map { .string($0.rawValue) }
        case .subrole: (try? session.read(.subrole, of: match)).map(Value.string)
        case .isMinimized: (try? session.read(.minimized, of: match)).map(Value.bool)
        case .canMove: (try? session.isSettable(.position, of: match)).map(Value.bool)
        case .canResize: (try? session.isSettable(.size, of: match)).map(Value.bool)
        case .title: (try? session.read(.title, of: match)).map(Value.string)
        default: nil
        }
      })
    }
  }

  nonisolated static func verifiedAccessibilityValues(
    _ fields: Set<Field>, verify: () throws -> Bool, read: (Field) -> Value?,
  ) rethrows -> [Field: Value]? {
    guard try verify() else { return nil }

    var values: [Field: Value] = [:]
    for field in fields {
      if field == .title, try !verify() { return nil }
      values[field] = read(field)
    }
    return try verify() ? values : nil
  }
}
