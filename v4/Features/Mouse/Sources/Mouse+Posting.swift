import ApplicationServices
import Carbon

public extension Mouse {
  enum ClickKind: Sendable {
    case click, doubleClick, rightClick
  }

  enum PostingError: Error {
    case eventPostingUnavailable, eventCreationFailed
  }

  /// Submits one click pair to the verified process without moving or restoring
  /// the pointer explicitly. The host supplies a final synchronous check.
  /// Core Graphics does not report delivery.
  static func postClick(
    _ kind: ClickKind = .click, at point: CGPoint, to pid: pid_t, stillVerified: () throws -> Bool,
  ) throws -> Bool {
    guard pid > 0, pid != getpid(), point.x.isFinite, point.y.isFinite else { return false }

    return try postClick((kind, point), canPost: {
      AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled()
    }, stillVerified: stillVerified, makeEvent: { type, point, button in
      CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
    }, send: { $0.postToPid(pid) })
  }

  internal static func postClick(
    _ click: (kind: ClickKind, point: CGPoint), canPost: () -> Bool, stillVerified: () throws -> Bool,
    makeEvent: (CGEventType, CGPoint, CGMouseButton) -> CGEvent?,
    send: (CGEvent) -> Void,
  ) throws -> Bool {
    try Task.checkCancellation()
    guard canPost() else { throw PostingError.eventPostingUnavailable }

    let (down, up) = try makeClickPair(click.kind, at: click.point, makeEvent: makeEvent)
    guard try stillVerified() else { return false }

    // After mouse-down, send its matching up even if cancellation arrives.
    try Task.checkCancellation()
    send(down)
    send(up)
    return true
  }

  /// Posts one click pair at an AX global screen point. Returns false when
  /// the original pointer cannot be read. Core Graphics does not report delivery.
  @MainActor
  @discardableResult
  static func post(_ kind: ClickKind, at point: CGPoint) async throws -> Bool {
    let source = CGEventSource(stateID: .hidSystemState)
    return try await PointerPoster(
      pointer: { CGEvent(source: nil)?.location },
      canPost: CGPreflightPostEventAccess,
      makeEvent: { type, point, button in
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
      },
      send: { $0.post(tap: $1) },
      wait: { try await Task.sleep(for: $0) },
    ).post(kind, at: point)
  }

  @MainActor internal struct PointerPoster {
    let pointer: () -> CGPoint?
    let canPost: () -> Bool
    let makeEvent: (CGEventType, CGPoint, CGMouseButton) -> CGEvent?
    let send: (CGEvent, CGEventTapLocation) -> Void
    let wait: (Duration) async throws -> Void

    func post(_ kind: ClickKind, at point: CGPoint) async throws -> Bool {
      try Task.checkCancellation()
      guard let original = pointer() else { return false }
      guard canPost() else { throw PostingError.eventPostingUnavailable }

      let (down, up) = try makeClickPair(kind, at: point, makeEvent: makeEvent)
      guard let restore = makeEvent(.mouseMoved, original, .left) else { throw PostingError.eventCreationFailed }

      restore.flags = []

      try Task.checkCancellation()
      send(down, .cghidEventTap)
      defer { send(restore, .cghidEventTap) }
      send(up, .cghidEventTap)
      try await wait(.milliseconds(50))
      return true
    }
  }

  private static func makeClickPair(
    _ kind: ClickKind, at point: CGPoint,
    makeEvent: (CGEventType, CGPoint, CGMouseButton) -> CGEvent?,
  ) throws -> (CGEvent, CGEvent) {
    let right = kind == .rightClick
    let button: CGMouseButton = right ? .right : .left
    guard let down = makeEvent(right ? .rightMouseDown : .leftMouseDown, point, button),
          let up = makeEvent(right ? .rightMouseUp : .leftMouseUp, point, button)
    else {
      throw PostingError.eventCreationFailed
    }

    let count: Int64 = kind == .doubleClick ? 2 : 1
    for event in [down, up] {
      event.flags = []
      event.setIntegerValueField(.mouseEventClickState, value: count)
    }
    return (down, up)
  }
}
