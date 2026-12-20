import AppKit
import Carbon

@MainActor
final class WindowSwitcherPicker: NSPanel {
  override var canBecomeKey: Bool { true }
  private let adapter = WindowSwitcherAX()
  private let label = NSTextField(labelWithString: "")
  private let source: NSRunningApplication
  private let current: () -> Bool
  private var pending: Task<Void, Never>?
  private var confirming = false
  private var transferringTo: WindowFocusTarget?
  private var dismissed = false
  var onDismiss: (() -> Void)?
  private lazy var session = WindowSwitcherSession(
    enumerate: { [adapter] in try await adapter.enumerate() },
    ownsFocus: { [weak self] in self?.ownsFocus == true },
  )

  private var ownsFocus: Bool {
    isKeyWindow && isVisible && current() && !source.isTerminated && NSWorkspace.shared.frontmostApplication == source
  }

  init(source: NSRunningApplication, current: @escaping () -> Bool) {
    self.source = source
    self.current = current
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 92),
      styleMask: [.titled, .nonactivatingPanel],
      backing: .buffered,
      defer: true
    )
    title = "Window Switcher"
    level = .floating
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    label.font = .preferredFont(forTextStyle: .headline)
    label.lineBreakMode = .byTruncatingMiddle
    label.frame = NSRect(x: 16, y: 49, width: 428, height: 26)
    contentView?.addSubview(label)
    let help = NSTextField(labelWithString: "↑ ↓ Select     Return Switch     Escape Cancel")
    help.frame = NSRect(x: 16, y: 14, width: 428, height: 22)
    contentView?.addSubview(help)
  }

  func present() {
    label.stringValue = "Loading windows…"
    center()
    makeKeyAndOrderFront(nil)
    pending = Task {
      do {
        try await session.open()
        displaySelection()
      } catch { dismiss() }
    }
  }

  private func displaySelection() {
    guard let index = session.index, ownsFocus else { return dismiss() }

    label.stringValue = "\(index + 1) of \(session.items.count)   \(session.items[index].element.title)"
    NSAccessibility.post(
      element: self,
      notification: .announcementRequested,
      userInfo: [
        .announcement: label.stringValue,
        .priority: NSAccessibilityPriorityLevel.medium.rawValue
      ]
    )
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Never forward the legacy quit or App Focus shortcuts to a menu.
    if event.modifierFlags.contains(.command), [kVK_ANSI_Q, kVK_Return].contains(Int(event.keyCode)) { return true }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    guard ownsFocus else { return dismiss() }

    if event.keyCode == kVK_Escape { return dismiss() }
    guard !confirming, let index = session.index,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return }

    switch Int(event.keyCode) {
    case kVK_UpArrow, kVK_DownArrow:
      session.move(forward: event.keyCode == kVK_DownArrow)
      displaySelection()
    case kVK_Return where !event.isARepeat:
      confirming = true
      let selected = session.items[index]
      pending = Task {
        defer { dismiss() }
        let verified = try? await session.confirm(activate: { item in
          self.transferringTo = item.target
          return try await self.adapter.activate(item, from: self.source) { self.ownsFocus }
        }, focused: { try await self.adapter.focused(selected) })
        if verified != true, !Task.isCancelled, ownsFocus { NSSound.beep() }
      }
    default: break
    }
  }

  override func resignKey() {
    super.resignKey()
    if let transferringTo, let app = NSWorkspace.shared.frontmostApplication, transferringTo.matches(app) { return }
    if isVisible { dismiss() }
  }

  func dismiss() {
    guard !dismissed else { return }

    dismissed = true
    pending?.cancel()
    pending = nil
    session.cancel()
    if isVisible { orderOut(nil) }
    onDismiss?()
  }
}
