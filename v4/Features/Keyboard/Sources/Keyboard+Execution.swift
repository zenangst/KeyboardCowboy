import CoreGraphics
import KeyCodeSystem
import MachPortSystem

public enum Keyboard {
  public enum ExecutionError: Error, Equatable {
    case posterUnavailable
    case postingNotPermitted
    case unresolvedKey(String)
    case invalidKeyCode(Int)
  }

  /// Looks up an unmodified key by display value in the caller's keyboard layout.
  public typealias KeyLookup = @MainActor (_ displayValue: String) -> Int?

  /// Posts each shortcut as a down/up pair, in input order, at least once.
  /// Use the active tap's poster so the tap ignores its own synthetic events.
  /// Stops at the first error; earlier events are not rolled back. Core Graphics
  /// does not confirm delivery.
  @MainActor
  @discardableResult
  public static func execute(
    _ shortcuts: [Shortcut], iterations: Int = 1,
    using poster: MachPortSystem.KeyboardEventPoster?, lookup: KeyLookup,
  ) throws -> [CGEvent] {
    try execute(shortcuts, iterations: iterations, using: poster, resolve: { lookup($0.uppercased()) ?? lookup($0) })
  }

  /// Executes against a reusable layout snapshot, without querying the input
  /// source during posting. Shortcut modifiers are applied after key lookup.
  @MainActor
  @discardableResult
  public static func execute(
    _ shortcuts: [Shortcut], iterations: Int = 1,
    using poster: MachPortSystem.KeyboardEventPoster?, layout: KeyCodeSystem.Layout,
  ) throws -> [CGEvent] {
    try execute(shortcuts, iterations: iterations, using: poster, resolve: { keyCode(for: $0, in: layout) })
  }

  static func keyCode(for key: String, in layout: KeyCodeSystem.Layout) -> Int? {
    let upper = key.uppercased()
    if let code = layout.keyCode(for: upper) { return code }
    if key != upper, let code = layout.keyCode(for: key) { return code }
    let lower = key.lowercased()
    guard lower != key, lower != upper else { return nil }

    return layout.keyCode(for: lower)
  }

  @MainActor
  private static func execute(
    _ shortcuts: [Shortcut], iterations: Int,
    using poster: MachPortSystem.KeyboardEventPoster?, resolve: KeyLookup,
  ) throws -> [CGEvent] {
    guard let poster else { throw ExecutionError.posterUnavailable }

    return try execute(shortcuts, iterations: iterations, resolve: resolve, canPost: CGPreflightPostEventAccess) {
      try poster.post(keyCode: $0, action: $1, flags: $2)
    }
  }

  @MainActor
  static func execute(
    _ shortcuts: [Shortcut], iterations: Int, lookup: KeyLookup, canPost: () -> Bool,
    post: (CGKeyCode, MachPortSystem.KeyboardEventPoster.KeyAction, CGEventFlags) throws -> CGEvent,
  ) throws -> [CGEvent] {
    try execute(
      shortcuts,
      iterations: iterations,
      resolve: { lookup($0.uppercased()) ?? lookup($0) },
      canPost: canPost,
      post: post,
    )
  }

  @MainActor
  static func execute(
    _ shortcuts: [Shortcut], iterations: Int, resolve: KeyLookup, canPost: () -> Bool,
    post: (CGKeyCode, MachPortSystem.KeyboardEventPoster.KeyAction, CGEventFlags) throws -> CGEvent,
  ) throws -> [CGEvent] {
    guard !shortcuts.isEmpty else { return [] }
    guard canPost() else { throw ExecutionError.postingNotPermitted }

    var events: [CGEvent] = []
    for _ in 0 ..< max(1, iterations) {
      for shortcut in shortcuts {
        let key = shortcut.key
        guard let resolved = resolve(key) else {
          throw ExecutionError.unresolvedKey(key)
        }
        guard let code = CGKeyCode(exactly: resolved) else {
          throw ExecutionError.invalidKeyCode(resolved)
        }

        let flags = shortcut.eventFlags(for: code)
        try events.append(post(code, .down, flags))
        try events.append(post(code, .up, flags))
      }
    }
    return events
  }
}
