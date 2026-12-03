import CoreGraphics

extension Operation {
  enum RaiseVerifiedWindow {
    enum Result: Sendable { case raised, ineligible, stale }

    /// The caller keeps these elements inside one accessibility transaction.
    static func run<Window>(
      id: CGWindowID,
      windows: () throws -> [Window],
      identity: (Window) throws -> CGWindowID?,
      isCurrent: () throws -> Bool,
      isEligible: (Window) throws -> Bool = { _ in true },
      raise: (Window) throws -> Void,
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

      try raise(target)
      return .raised
    }
  }
}
