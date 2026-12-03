import CoreGraphics
import SpaceMoveBridge

public extension Spaces {
  /// Requests a move using the macOS 27 window-management bridge. Verify membership after submission.
  @MainActor
  static func submitWindowMove(_ window: CGWindowID, to destination: UInt64) -> Bool {
    isSupported && KCSendWindowToSpace(window, destination)
  }
}
