import ApplicationServices
import Darwin
import Foundation

public extension AccessibilitySystem.Session {
  /// Checks ownership at lookup time. Callers still verify visibility and freshness before acting.
  func windowIDCandidate(
    for window: AccessibilitySystem.Element, matching expected: CGWindowID? = nil,
  ) throws -> CGWindowID? {
    try windowIDCandidate(for: window, ownedBy: processIdentifier(of: application), matching: expected)
  }

  /// Directional focus may inspect another process within the same transaction.
  func windowIDCandidate(
    for window: AccessibilitySystem.Element, ownedBy pid: pid_t, matching expected: CGWindowID? = nil,
  ) throws -> CGWindowID? {
    try verifiedWindowID(for: window, ownedBy: pid, matching: expected, lookup: { handle in
      AccessibilitySystem.WindowID.withLookup { lookup in handle.native.flatMap(lookup) } ?? nil
    }, rows: AccessibilitySystem.WindowID.rows)
  }

  /// One fresh compositor snapshot per inventory. Preserve AX order, duplicates and missing IDs.
  func windowIDCandidates(for windows: [AccessibilitySystem.Element]) throws -> [CGWindowID?] {
    if windows.count == 1, let window = windows.first { return [try windowIDCandidate(for: window)] }

    let pid = try processIdentifier(of: application)
    return try AccessibilitySystem.WindowID.withLookup { lookup in
      try verifiedWindowIDs(for: windows, ownedBy: pid, lookup: { $0.native.flatMap(lookup) },
                            rows: AccessibilitySystem.WindowID.rows)
    } ?? Array(repeating: nil, count: windows.count)
  }

  private func axWindowID(
    for window: AccessibilitySystem.Element, ownedBy pid: pid_t,
    lookup: (AccessibilitySystem.Handle) -> CGWindowID?,
  ) throws -> CGWindowID? {
    let handle = try handle(for: window)
    // A hit-test session may itself be rooted at a window, not the application.
    guard pid > 0, handle != transport.application(pid), try processIdentifier(of: window) == pid else { return nil }

    let id = lookup(handle)
    try checkpoint()
    guard let id, id != kCGNullWindowID else { return nil }

    return id
  }

  internal func verifiedWindowID(
    for window: AccessibilitySystem.Element, ownedBy pid: pid_t, matching expected: CGWindowID? = nil,
    lookup: (AccessibilitySystem.Handle) -> CGWindowID?, rows: (CGWindowID) -> [NSDictionary]?,
  ) throws -> CGWindowID? {
    guard let id = try axWindowID(for: window, ownedBy: pid, lookup: lookup),
          expected == nil || expected == id else { return nil }

    let descriptions = rows(id)
    try checkpoint()
    guard let descriptions, descriptions.count == 1, let row = descriptions.first,
          row[kCGWindowNumber] as? CGWindowID == id, row[kCGWindowOwnerPID] as? pid_t == pid else { return nil }

    return id
  }

  internal func verifiedWindowIDs(
    for windows: [AccessibilitySystem.Element], ownedBy pid: pid_t,
    lookup: (AccessibilitySystem.Handle) -> CGWindowID?, rows: ([CGWindowID]) -> [NSDictionary]?,
  ) throws -> [CGWindowID?] {
    let ids = try windows.map { try axWindowID(for: $0, ownedBy: pid, lookup: lookup) }
    let verified = AccessibilitySystem.WindowID.verified(ids, ownedBy: pid, rows: rows)
    try checkpoint()
    return verified
  }
}

extension AccessibilitySystem {
  enum WindowID {
    static func verified(
      _ ids: [CGWindowID?], ownedBy pid: pid_t, rows: ([CGWindowID]) -> [NSDictionary]?,
    ) -> [CGWindowID?] {
      let requested = Set(ids.compactMap(\.self))
      guard !requested.isEmpty else { return ids }
      guard let descriptions = rows(Array(requested)) else { return Array(repeating: nil, count: ids.count) }

      var owners: [CGWindowID: pid_t] = [:]
      for row in descriptions {
        guard let id = row[kCGWindowNumber] as? CGWindowID, requested.contains(id) else {
          return Array(repeating: nil, count: ids.count)
        }

        // Even identical duplicate descriptions make this ID ambiguous.
        owners[id] = owners[id] == nil ? (row[kCGWindowOwnerPID] as? pid_t ?? 0) : 0
      }
      return ids.map { $0.flatMap { owners[$0] == pid ? $0 : nil } }
    }

    static func rows(_ ids: [CGWindowID]) -> [NSDictionary]? {
      // Quartz expects pointer-sized window IDs, not boxed numbers.
      var raw = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
      guard let array = CFArrayCreate(nil, &raw, raw.count, nil) else { return nil }

      return CGWindowListCreateDescriptionFromArray(array) as? [NSDictionary]
    }

    static func rows(_ id: CGWindowID) -> [NSDictionary]? {
      // Quartz expects a pointer-sized window ID, not a boxed number.
      var rawID = UnsafeRawPointer(bitPattern: UInt(id))
      guard let ids = CFArrayCreate(nil, &rawID, 1, nil) else { return nil }

      return CGWindowListCreateDescriptionFromArray(ids) as? [NSDictionary]
    }

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> Int32

    /// Keep the function pointer scoped to the open handle and this call.
    static func withLookup<Result>(_ operation: ((AXUIElement) -> CGWindowID?) throws -> Result) rethrows -> Result? {
      guard let process = dlopen(nil, RTLD_LAZY) else { return nil }

      defer { dlclose(process) }
      guard let address = dlsym(process, "_AXUIElementGetWindow") else { return nil }

      let getWindow = unsafeBitCast(address, to: GetWindow.self)
      return try operation { element in
        var id = kCGNullWindowID
        let status = getWindow(element, &id)
        return status == AXError.success.rawValue && id != kCGNullWindowID ? id : nil
      }
    }
  }
}
