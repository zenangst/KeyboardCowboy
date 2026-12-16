import Carbon
import Foundation
import KeyboardTriggers

/// In-memory only. No event tap, automatic playback or persisted authorization.
@MainActor
final class MacroSession {
  typealias Stroke = KeyboardTriggers.Signature

  struct Scope: Equatable {
    let bundleID: String
    /// Renew on every focus, permission or configuration transition, including away and back.
    let generation: UUID
  }

  enum Action { case record, remove }
  enum Step: Equatable {
    case tap(Stroke)
    case workflow(String)
  }

  private struct Key: Hashable {
    let bundleID: String
    let stroke: Stroke
  }

  private enum State {
    case idle, choosing(Action), recording(Key), removing(Key), playing
  }

  private let currentScope: () -> Scope?
  private var recordings: [Key: [Step]] = [:]
  private var staged: [Step] = []
  private var state = State.idle
  private var scope: Scope?
  private var token: UUID?

  init(currentScope: @escaping () -> Scope?) {
    self.currentScope = currentScope
  }

  func cancel() {
    state = .idle
    staged.removeAll()
    scope = nil
    token = nil
  }

  private func start(_ state: State) -> UUID? {
    let current = currentScope()
    if scope != current { cancel() }
    guard case .idle = self.state, !Task.isCancelled, let scope = current, !scope.bundleID.isEmpty else { return nil }

    self.scope = scope
    self.state = state
    token = UUID()
    return token
  }

  private func valid(_ id: UUID) -> Bool {
    guard token == id else { return false }
    guard !Task.isCancelled, scope == currentScope() else {
      cancel()
      return false
    }

    return true
  }

  func begin(_ action: Action) -> UUID? {
    start(.choosing(action))
  }

  func recording(for stroke: Stroke) -> [Step]? {
    guard let current = currentScope() else { return nil }

    return recordings[Key(bundleID: current.bundleID, stroke: stroke)]
  }

  func choose(_ stroke: Stroke, for id: UUID) -> Bool {
    guard valid(id), case let .choosing(action) = state, let scope else { return false }

    let key = Key(bundleID: scope.bundleID, stroke: stroke)
    switch action {
    case .record: state = .recording(key)
    case .remove:
      guard recordings[key] != nil else {
        cancel()
        return false
      }

      state = .removing(key)
    }
    return true
  }

  func append(_ step: Step, to id: UUID) -> Bool {
    guard valid(id), case let .recording(key) = state, step != .tap(key.stroke) else { return false }

    staged.append(step)
    return true
  }

  func confirm(_ stroke: Stroke, for id: UUID) -> Bool {
    guard valid(id) else { return false }

    defer { cancel() }
    switch state {
    case let .recording(key) where key.stroke == stroke && !staged.isEmpty:
      recordings[key] = staged
    case let .removing(key) where key.stroke == stroke:
      recordings[key] = nil
    default: return false
    }
    return true
  }

  func play(_ stroke: Stroke, iterations: Int = 1, wait: (Duration) async throws -> Void,
            perform: (Step) async throws -> Bool) async throws -> Bool
  {
    guard let id = start(.playing) else { return false }

    defer { if token == id { cancel() } }
    guard let scope, let steps = recordings[Key(bundleID: scope.bundleID, stroke: stroke)] else { return false }

    for _ in 0 ..< min(10, max(1, iterations)) {
      for step in steps {
        if case let .tap(key) = step, [kVK_Return, kVK_Escape].contains(Int(key.keyCode)) {
          try await wait(.milliseconds(25))
        }
        guard valid(id), try await perform(step), valid(id) else { return false }

        try await wait(.milliseconds(5))
        guard valid(id) else { return false }
      }
    }
    return true
  }
}
