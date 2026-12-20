import Carbon
import Foundation
import KeyboardTriggers

/// Only the focused controls can collect steps. Slots never register as shortcuts.
@MainActor
final class NavigationMacros {
  typealias Stroke = MacroSession.Stroke
  private var scope: MacroSession.Scope?
  private lazy var session = MacroSession { [weak self] in self?.scope }
  private var edit: UUID?
  private var slot = Stroke(keyCode: 1, flags: 0)
  private(set) var removing = false
  private(set) var steps: [Stroke] = []
  private(set) var playing = false
  var editing: Bool { edit != nil }

  func open(bundleID: String, remove: Bool) {
    close()
    scope = .init(bundleID: bundleID, generation: UUID())
    removing = remove
    select(1)
  }

  func close() {
    session.cancel()
    scope = nil
    edit = nil
    playing = false
    steps.removeAll()
  }

  func select(_ number: Int) {
    guard scope != nil, !playing, (1 ... 9).contains(number) else { return }

    session.cancel()
    edit = nil
    slot = Stroke(keyCode: UInt16(number), flags: 0)
    steps = session.recording(for: slot)?.compactMap {
      if case let .tap(stroke) = $0 { stroke } else { nil }
    } ?? []
  }

  func begin() {
    guard !playing, !editing, let id = session.begin(removing ? .remove : .record),
          session.choose(slot, for: id) else { return }

    edit = id
    if !removing { steps.removeAll() }
  }

  static func arrow(_ code: UInt16) -> String? {
    switch Int(code) {
    case kVK_LeftArrow: "←"
    case kVK_RightArrow: "→"
    case kVK_UpArrow: "↑"
    case kVK_DownArrow: "↓"
    default: nil
    }
  }

  func receive(code: UInt16, flags: CGEventFlags, sourcePID: Int64, repeated: Bool) {
    guard let edit, !removing, !repeated, sourcePID == 0, steps.count < 32,
          Self.arrow(code) != nil,
          flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty else { return }

    let stroke = Stroke(keyCode: code, flags: flags.contains(.maskShift) ? CGEventFlags.maskShift.rawValue : 0)
    if session.append(.tap(stroke), to: edit) { steps.append(stroke) }
  }

  func confirm() -> Bool {
    guard let edit, !steps.isEmpty else { return false }

    let confirmed = session.confirm(slot, for: edit)
    self.edit = nil
    if removing || !confirmed { steps.removeAll() }
    return confirmed
  }

  func play(
    authorized: () -> Bool,
    focused: () async throws -> Bool,
    tap: (Stroke) throws -> Void
  ) async throws -> Bool {
    guard let scope, !removing, !editing, !playing, !steps.isEmpty, authorized() else { return false }

    playing = true
    defer { if self.scope == scope { playing = false } }
    return try await session.play(slot, wait: { try await Task.sleep(for: $0) }, perform: { step in
      guard case let .tap(stroke) = step, Self.arrow(stroke.keyCode) != nil,
            authorized(), try await focused(), !Task.isCancelled, self.scope == scope,
            authorized() else { return false }

      try tap(stroke)
      return true
    })
  }
}
