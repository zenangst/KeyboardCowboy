import AccessibilitySystem
import AppKit
import Carbon
import MachPortSystem

@MainActor
final class NavigationMacroPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  private let controls: NavigationMacros
  private let current: () -> Bool
  private let focused: () async throws -> Bool
  private let pid: pid_t
  private let slots = NSSegmentedControl(
    labels: (1 ... 9).map(String.init),
    trackingMode: .selectOne,
    target: nil,
    action: nil,
  )
  private let preview = NSTextField(wrappingLabelWithString: "")
  private let change = NSButton()
  private let confirmDelete = NSButton()
  private let play = NSButton()
  private var playback: Task<Void, Never>?
  private var closed = false
  var onDismiss: (() -> Void)?

  static func present(
    _ controls: NavigationMacros,
    remove: Bool,
    app: NSRunningApplication,
    windowID: CGWindowID,
    current: @escaping () -> Bool,
  ) async throws -> NavigationMacroPanel? {
    guard let bundle = app.bundleIdentifier, let date = app.launchDate, current() else { return nil }

    let target = WindowFocusTarget(id: windowID, pid: app.processIdentifier, launchDate: date)
    let client = AccessibilitySystem.Client()
    let identity = try await client
      .withApplication(processIdentifier: target.pid) { session -> AccessibilitySystem.Session.WindowIdentity? in
        guard let window = try session.focusedWindow(), try session.windowIDCandidate(for: window) == target.id,
              try session.read(.subrole, of: window) == kAXStandardWindowSubrole,
              try session.attachedSheets(of: window).isEmpty else { return nil }

        return try session.windowIdentity(window)
      }
    guard let identity, !Task.isCancelled, current(), target.matches(app),
          target.exists(onScreenOnly: true) else { return nil }

    let panel = NavigationMacroPanel(controls: controls, pid: target.pid, current: current) {
      try await client.withApplication(processIdentifier: target.pid) { session in
        guard let window = try session.focusedWindow(), try session.matchesWindow(identity, window),
              try session.windowIDCandidate(for: window) == target.id, try session.attachedSheets(of: window).isEmpty,
              target.matches(app), target.exists(onScreenOnly: true) else { return false }

        return try session.focusedWindow() == window
      }
    }
    controls.open(bundleID: bundle, remove: remove)
    panel.title = "\(remove ? "Delete Navigation Macro" : "Navigation Macros") — \(app.localizedName ?? bundle)"
    panel.updateControls()
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    return panel
  }

  private init(
    controls: NavigationMacros,
    pid: pid_t,
    current: @escaping () -> Bool,
    focused: @escaping () async throws -> Bool,
  ) {
    self.controls = controls
    self.pid = pid
    self.current = current
    self.focused = focused
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 184),
      styleMask: [.titled, .nonactivatingPanel],
      backing: .buffered,
      defer: true,
    )
    level = .floating
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    slots.selectedSegment = 0
    slots.target = self
    slots.action = #selector(selectSlot)
    slots.setAccessibilityLabel("Macro slot")
    change.target = self
    change.action = #selector(edit)
    confirmDelete.title = "Confirm deletion"
    confirmDelete.target = self
    confirmDelete.action = #selector(deleteSlot)
    play.title = "Play once"
    play.target = self
    play.action = #selector(playOnce)
    let cancel = NSButton(title: "Cancel", target: self, action: #selector(dismiss))
    cancel.keyEquivalent = "\u{1b}"
    let actions = NSStackView(views: [confirmDelete, cancel, play, change])
    let stack = NSStackView(views: [slots, preview, actions])
    stack.orientation = .vertical
    stack.distribution = .equalSpacing
    stack.frame = contentView!.bounds.insetBy(dx: 18, dy: 16)
    preview.preferredMaxLayoutWidth = stack.frame.width
    contentView?.addSubview(stack)
  }

  private var authorized: Bool { !closed && isKeyWindow && current() }

  private func updateControls() {
    let empty = controls.steps.isEmpty
    slots.isEnabled = !controls.editing && !controls.playing
    play.isHidden = controls.removing || controls.editing
    play.isEnabled = !empty && !controls.playing
    confirmDelete.isHidden = !controls.removing || !controls.editing
    change.title = controls.removing ? "Delete…" : (controls.editing ? "Save" : empty ? "Record" : "Replace…")
    change.isEnabled = !controls
      .playing && (controls.removing ? !controls.editing && !empty : !controls.editing || !empty)
    let steps = controls.steps
      .map { ($0.flags == 0 ? "" : "⇧") + (NavigationMacros.arrow($0.keyCode) ?? "") }
      .joined(separator: " ")
    preview
      .stringValue = (controls.editing && !controls
        .removing ? "Recording arrows and Shift-arrows only (32 max)\n" : "") +
      (empty ? "Empty slot" : steps)
  }

  @objc private func selectSlot() {
    guard authorized else { return dismiss() }

    controls.select(slots.selectedSegment + 1)
    updateControls()
  }

  @objc private func edit() {
    guard authorized else { return dismiss() }

    if controls.editing {
      guard !controls.removing, controls.confirm() else { return dismiss() }
    } else {
      controls.begin()
      makeFirstResponder(nil)
    }
    updateControls()
  }

  @objc private func deleteSlot() {
    defer { dismiss() }
    guard authorized, controls.removing, controls.editing else { return }

    _ = controls.confirm()
  }

  override func keyDown(with event: NSEvent) {
    guard authorized, event.keyCode != kVK_Escape else { return dismiss() }
    guard let cg = event.cgEvent, cg.type == .keyDown else { return }

    controls.receive(
      code: event.keyCode,
      flags: cg.flags,
      sourcePID: cg.getIntegerValueField(.eventSourceUnixProcessID),
      repeated: event.isARepeat,
    )
    updateControls()
  }

  @objc private func playOnce() {
    guard authorized, playback == nil else { return }

    playback = Task {
      defer { dismiss() }
      let poster = MachPortSystem.KeyboardEventPoster(
        eventSource: nil,
        syntheticSignature: KeyboardActivation.syntheticSignature,
      )
      let played = try? await controls.play(authorized: { self.authorized }, focused: focused, tap: { stroke in
        let flags = CGEventFlags(rawValue: stroke.flags).union([.maskSecondaryFn, .maskNumericPad])
        let down = try poster.createEvent(keyCode: stroke.keyCode, action: .down, flags: flags)
        let up = try poster.createEvent(keyCode: stroke.keyCode, action: .up, flags: flags)
        down.postToPid(self.pid)
        up.postToPid(self.pid)
      })
      if played != true, authorized { NSSound.beep() }
    }
  }

  override func resignKey() {
    super.resignKey()
    dismiss()
  }

  @objc func dismiss() {
    guard !closed else { return }

    closed = true
    playback?.cancel()
    controls.close()
    orderOut(nil)
    onDismiss?()
  }
}
