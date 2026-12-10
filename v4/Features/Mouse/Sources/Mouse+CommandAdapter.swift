import AccessibilitySystem
import Commands
import CoreGraphics

public extension Mouse {
  /// The saved-workflow host supplies a resolver and a verified, PID-directed
  /// submitter. Absolute coordinates require a separate verified submitter.
  @MainActor
  static func executeSavedClick(
    _ command: Command.Mouse,
    resolve: (Anchor) async throws -> CGPoint?,
    submitVerifiedAbsoluteClick: ((ClickKind, Int, Int) async throws -> Bool)? = nil,
    submitVerifiedClick: (ClickKind, CGPoint) async throws -> Bool,
  ) async throws -> Bool {
    guard command.meta.isEnabled else { return false }

    let (kind, anchor) = executionTarget(for: command.kind)
    if case let .custom(x, y) = anchor {
      guard let submitVerifiedAbsoluteClick else { return false }

      try Task.checkCancellation()
      return try await submitVerifiedAbsoluteClick(kind, x, y)
    }

    return try await execute(kind, resolve: {
      guard let point = try await resolve(anchor),
            point.x.isFinite, point.y.isFinite else { return nil }

      return point
    }, post: submitVerifiedClick)
  }

  /// The host supplies workflow context and applies command metadata policy.
  @MainActor
  @discardableResult
  static func execute(
    _ command: Command.Mouse,
    selectedText: String = "",
    applicationBundleIdentifier: String? = nil,
    using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> Bool {
    let (kind, anchor) = executionTarget(for: command.kind)
    return try await execute(kind, at: anchor, selectedText: selectedText,
                             applicationBundleIdentifier: applicationBundleIdentifier, using: accessibility)
  }

  internal static func executionTarget(for kind: Command.Mouse.Kind) -> (ClickKind, Anchor) {
    switch kind {
    case .click(.focused(let anchor)): (.click, executionAnchor(anchor))
    case .doubleClick(.focused(let anchor)): (.doubleClick, executionAnchor(anchor))
    case .rightClick(.focused(let anchor)): (.rightClick, executionAnchor(anchor))
    }
  }

  private static func executionAnchor(_ anchor: Command.Mouse.Anchor) -> Anchor {
    switch anchor {
    case .topLeading: .topLeading
    case .top: .top
    case .topTrailing: .topTrailing
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    case .bottomLeading: .bottomLeading
    case .bottom: .bottom
    case .bottomTrailing: .bottomTrailing
    case .custom(let x, let y): .custom(x: x, y: y)
    }
  }
}
