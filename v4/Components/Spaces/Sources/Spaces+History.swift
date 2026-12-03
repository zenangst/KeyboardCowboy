public extension Spaces {
  /// The origin of the last confirmed jump on each display.
  struct History: Sendable {
    private var origins: [String: UInt64] = [:]

    public init() {}

    public func previousSpace(in current: Snapshot) -> UInt64? {
      guard let id = origins[current.displayID], id != current.currentID,
            current.distance(toSpace: id) != nil else { return nil }

      return id
    }

    /// Update once per jump, after the destination has settled, not per swipe.
    @discardableResult
    public mutating func recordJump(from start: Snapshot, to end: Snapshot, expectedID: UInt64) -> Bool {
      guard start.displayID == end.displayID, start.currentID != expectedID,
            end.currentID == expectedID, start.distance(toSpace: expectedID) != nil else { return false }

      origins[start.displayID] = start.currentID
      return true
    }
  }
}
