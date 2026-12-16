import Foundation
import Observation

@MainActor @Observable
final class SessionModeMenu {
  struct Item: Identifiable, Equatable {
    let id: String
    let name: String
    let key: LegacyUserModeState.Key
    let enabled: Bool
    let generation: UUID
    let session: UUID
    let revision: Int
  }

  var items: [Item] = []
}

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
  private var menuEntries: Set<Key> = []
  private(set) var enabledModes: Set<Key> = []

  func generation(_ key: Key, enabled: Bool) -> UUID? {
    enabledModes.contains(key) == enabled ? generations[key] : nil
  }

  /// Pass nil when approval is pending or the configuration is unavailable or stale.
  mutating func update(approvedModes: Set<Key>?) {
    let available = approvedModes ?? []
    menuEntries.formIntersection(available)
    enabledModes.formIntersection(available)
    generations = Dictionary(uniqueKeysWithValues: available.map { ($0, generations[$0] ?? UUID()) })
  }

  mutating func enterFromMenu(_ key: Key) throws(Failure) {
    if try apply(.enable, to: key) { menuEntries.insert(key) }
  }

  mutating func endMenuSession() {
    for key in menuEntries {
      enabledModes.remove(key)
      generations[key] = UUID()
    }
    menuEntries.removeAll()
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
    menuEntries.remove(key)
    generations[key] = UUID()
    return true
  }
}
