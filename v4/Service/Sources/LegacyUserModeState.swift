struct LegacyUserModeState {
  struct Key: Hashable, Sendable {
    let configurationID: String
    let modeID: String
  }

  enum Action: Sendable {
    case enable, disable, toggle
  }

  enum Failure: Error {
    case unknownMode
  }

  private var availableModes: Set<Key> = []
  private(set) var enabledModes: Set<Key> = []

  /// Pass nil when approval is pending or the configuration is unavailable or stale.
  mutating func update(approvedModes: Set<Key>?) {
    availableModes = approvedModes ?? []
    enabledModes.formIntersection(availableModes)
  }

  /// Returns whether the command changed this session's state.
  mutating func apply(_ action: Action, to key: Key) throws(Failure) -> Bool {
    guard availableModes.contains(key) else { throw .unknownMode }

    switch action {
    case .enable: return enabledModes.insert(key).inserted
    case .disable: return enabledModes.remove(key) != nil
    case .toggle:
      if enabledModes.remove(key) == nil { enabledModes.insert(key) }
      return true
    }
  }
}
