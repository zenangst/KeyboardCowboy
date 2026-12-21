import AccessibilitySystem
import ApplicationServices
import CoreGraphics

extension Operation {
  enum RaiseVerifiedWindow {
    enum Result: Sendable { case raised, activated, ineligible, stale, unsupported }

    /// The caller keeps these elements inside one accessibility transaction.
    static func run<Window>(
      id: CGWindowID,
      windows: () throws -> [Window],
      identity: (Window) throws -> CGWindowID?,
      isCurrent: () throws -> Bool,
      isEligible: (Window) throws -> Bool = { _ in true },
      raise: (Window) throws -> Void,
      activateFocused: (Window) throws -> Bool = { _ in false },
    ) throws -> Result {
      guard id != 0 else { return .stale }

      var target: Window?
      for window in try windows() where try identity(window) == id {
        guard target == nil else { return .stale }

        target = window
      }
      guard let target else { return .stale }

      let eligible = try isEligible(target)
      guard try identity(target) == id, try isCurrent() else { return .stale }

      try Task.checkCancellation()
      guard eligible else { return .ineligible }

      do {
        try raise(target)
        return .raised
      } catch let failure as AccessibilitySystem.Failure {
        guard failure.operation == kAXRaiseAction,
              failure.kind == .actionUnsupported || failure.kind == .attributeUnsupported else { throw failure }

        // Some windows advertise AXRaise but reject it when invoked.
        guard try identity(target) == id, try isCurrent() else { return .stale }

        try Task.checkCancellation()
        return try activateFocused(target) ? .activated : .unsupported
      }
    }
  }
}
