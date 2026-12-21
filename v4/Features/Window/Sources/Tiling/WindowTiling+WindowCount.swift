import AccessibilitySystem
import Darwin

public extension WindowTiling {
  enum ArrangementSide: Sendable {
    case left, right
  }

  /// Resolves the native action for the caller's eligible window count.
  /// Dynamic arrangements need a classified side when two or more windows
  /// are available. A nonpositive count produces no action.
  static func resolvedAction(
    _ action: Action, eligibleWindowCount count: Int, dynamicSide: ArrangementSide? = nil,
  ) -> Action? {
    guard count > 0 else { return nil }

    switch action {
    case .arrangeLeftRight, .arrangeRightLeft, .arrangeTopBottom, .arrangeBottomTop:
      return count == 1 ? .fill : action
    case .arrangeLeftQuarters, .arrangeRightQuarters, .arrangeTopQuarters, .arrangeBottomQuarters:
      if count == 1 { return .fill }
      guard count == 2 else { return action }

      return twoWindowAction(action)
    case .arrangeQuarters:
      return quarters(count)
    case .arrangeDynamicQuarters:
      return dynamicQuarters(count, side: dynamicSide)
    default:
      return action
    }
  }

  private static func dynamicQuarters(_ count: Int, side dynamicSide: ArrangementSide?) -> Action? {
    if count == 1 { return .fill }
    guard let dynamicSide else { return nil }

    switch dynamicSide {
    case .left: return count == 2 ? .arrangeLeftRight : .arrangeLeftQuarters
    case .right: return count == 2 ? .arrangeRightLeft : .arrangeRightQuarters
    }
  }

  private static func twoWindowAction(_ action: Action) -> Action {
    switch action {
    case .arrangeLeftQuarters: .arrangeLeftRight
    case .arrangeRightQuarters: .arrangeRightLeft
    case .arrangeTopQuarters: .arrangeTopBottom
    default: .arrangeBottomTop
    }
  }

  private static func quarters(_ count: Int) -> Action {
    switch count {
    case 1: .fill
    case 2: .arrangeLeftRight
    case 3: .arrangeLeftQuarters
    default: .arrangeQuarters
    }
  }

  /// Executes the count-adjusted action. The caller supplies a fresh count
  /// for the target layout; macOS still selects the participating windows.
  @discardableResult
  static func execute(
    _ action: Action, in processIdentifier: pid_t, eligibleWindowCount: Int,
    dynamicSide: ArrangementSide? = nil, using accessibility: AccessibilitySystem.Client = .init(),
  ) async throws -> Bool {
    guard let resolved = resolvedAction(action, eligibleWindowCount: eligibleWindowCount, dynamicSide: dynamicSide)
    else {
      return false
    }

    return try await execute(resolved, in: processIdentifier, using: accessibility)
  }
}
