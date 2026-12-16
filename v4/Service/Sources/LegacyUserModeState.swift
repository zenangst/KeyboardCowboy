import Foundation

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

  private var generations: [Key: UUID] = [:]
  private(set) var enabledModes: Set<Key> = []

  func generation(_ key: Key, enabled: Bool) -> UUID? {
    enabledModes.contains(key) == enabled ? generations[key] : nil
  }

  /// Pass nil when approval is pending or the configuration is unavailable or stale.
  mutating func update(approvedModes: Set<Key>?) {
    let available = approvedModes ?? []
    enabledModes.formIntersection(available)
    generations = Dictionary(uniqueKeysWithValues: available.map { ($0, generations[$0] ?? UUID()) })
  }

  /// Returns whether the command changed this session's state.
  mutating func apply(_ action: Action, to key: Key) throws(Failure) -> Bool {
    guard generations[key] != nil else { throw .unknownMode }

    switch action {
    case .enable:
      guard enabledModes.insert(key).inserted else { return false }

    case .disable:
      guard enabledModes.remove(key) != nil else { return false }

    case .toggle:
      if enabledModes.remove(key) == nil { enabledModes.insert(key) }
    }
    generations[key] = UUID()
    return true
  }
}
