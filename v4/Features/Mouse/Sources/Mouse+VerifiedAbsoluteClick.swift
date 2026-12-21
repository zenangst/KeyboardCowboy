import CoreGraphics
import Foundation

public extension Mouse {
  /// Posts a legacy custom point in AX/Quartz global coordinates to the original window.
  /// The host must capture the original PID/window and synchronously recheck app identity,
  /// frontmost focus, and the AX hit in that window. It rechecks authorization
  /// after the display and overlay checks, immediately before submission.
  /// Call from the host's AX transaction. Verification and delivery are not atomic.
  static func postVerifiedAbsoluteClick(
    _ kind: ClickKind, legacyPoint: (x: Int, y: Int), target: (pid: pid_t, windowID: CGWindowID),
    stillMatchesFocusedHit: @escaping (CGPoint, CGWindowID) throws -> Bool,
    stillAuthorized: @escaping () throws -> Bool,
  ) throws -> Bool {
    try AbsoluteClickChecks(
      stillMatchesFocusedHit: stillMatchesFocusedHit,
      isOnDisplay: { point in
        var count: UInt32 = 0
        return CGGetDisplaysWithPoint(point, 0, nil, &count) == .success && count > 0
      },
      onScreenWindows: {
        CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
      },
      stillAuthorized: stillAuthorized,
    ).post(legacyPoint, target: target) { point, verify in
      try postClick(kind, at: point, to: target.pid, stillVerified: verify)
    }
  }
}

extension Mouse {
  struct AbsoluteClickChecks {
    let stillMatchesFocusedHit: (CGPoint, CGWindowID) throws -> Bool
    let isOnDisplay: (CGPoint) -> Bool
    let onScreenWindows: () -> [[String: Any]]?
    let stillAuthorized: () throws -> Bool

    func post(
      _ legacyPoint: (x: Int, y: Int), target: (pid: pid_t, windowID: CGWindowID),
      using post: (CGPoint, () throws -> Bool) throws -> Bool,
    ) throws -> Bool {
      let (pid, windowID) = target
      try Task.checkCancellation()
      guard pid > 0, pid != getpid(), windowID != kCGNullWindowID else { return false }

      let point = Anchor.custom(x: legacyPoint.x, y: legacyPoint.y).point(in: .zero)
      // AX hit testing takes floats; reject points it would round before checking the hit.
      guard Float(exactly: point.x) != nil, Float(exactly: point.y) != nil else { return false }

      return try post(point) {
        guard try stillMatchesFocusedHit(point, windowID), isOnDisplay(point),
              let windows = onScreenWindows(),
              isUncovered(point, in: windowID, ownedBy: pid, windows: windows) else { return false }

        return try stillAuthorized()
      }
    }
  }

  private static func isUncovered(
    _ point: CGPoint, in windowID: CGWindowID, ownedBy pid: pid_t, windows: [[String: Any]],
  ) -> Bool {
    let matches = windows.indices.filter { windows[$0][kCGWindowNumber as String] as? CGWindowID == windowID }
    guard matches.count == 1, let index = matches.first,
          windows[index][kCGWindowOwnerPID as String] as? pid_t == pid,
          windows[index][kCGWindowLayer as String] as? Int == 0 else { return false }

    // Quartz lists windows front to back. Treat covering bounds as an overlay
    // even when the covering window isn't exposed by AX.
    for (position, window) in windows[...index].enumerated() {
      guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
            frame.size.width >= 0, frame.size.height >= 0,
            [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
      else { return false }

      if position == index {
        return frame.minX < point.x && point.x < frame.maxX && frame.minY < point.y && point.y < frame.maxY
      }
      if frame.minX <= point.x, point.x <= frame.maxX, frame.minY <= point.y, point.y <= frame.maxY { return false }
    }
    return false
  }
}
