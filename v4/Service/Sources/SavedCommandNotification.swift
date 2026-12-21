import AppKit

@MainActor
final class SavedCommandNotification {
  enum Event: Equatable {
    case running, success(String), failure(String), dismiss
  }

  private var panel: NSPanel?
  private var dismissal: Task<Void, Never>?
  private var finishedCommandID: String?

  @discardableResult
  func present(id: String, event: Event) -> Bool {
    if event == .running, finishedCommandID == id { return false }
    // v3 publishes failures into an existing notification; only running and success open it.
    if case .failure = event, panel?.isVisible != true { return false }

    dismissal?.cancel()
    finishedCommandID = nil
    guard event != .dismiss, let screen = NSScreen.main else {
      panel?.orderOut(nil)
      return false
    }

    let text: String
    let color: NSColor
    switch event {
    case .running: (text, color) = ("Running…", .black)
    case let .success(output): (text, color) = (output, .controlAccentColor)
    case let .failure(message): (text, color) = (message, .systemRed)
    case .dismiss: return false
    }

    let panel = show(text, color: color, on: screen)
    if event != .running {
      finishedCommandID = id
      dismissal = Task {
        do {
          try await Task.sleep(for: .milliseconds(1500))
          finishedCommandID = nil
          for tick in 1 ... 7 {
            try await Task.sleep(for: .milliseconds(50))
            panel.alphaValue = 1 - CGFloat(tick) / 7
          }
          panel.orderOut(nil)
        } catch {}
      }
    }
    return true
  }

  private func show(_ text: String, color: NSColor, on screen: NSScreen) -> NSPanel {
    let panel = panel ?? NSPanel(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: true,
    )
    self.panel = panel
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: 18)
    label.textColor = .white
    label.alignment = .center
    let visible = screen.visibleFrame
    let width = min(max(128, label.fittingSize.width + 32), visible.width / 2)
    let height = min(
      max(38, label.sizeThatFits(.init(width: width - 32, height: .greatestFiniteMagnitude)).height + 16),
      visible.height / 2,
    )
    let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    content.wantsLayer = true
    content.layer?.backgroundColor = (color.blended(withFraction: 0.5, of: .black) ?? color).cgColor
    content.layer?.cornerRadius = min(24, height / 2)
    label.frame = content.bounds.insetBy(dx: 16, dy: 8)
    content.addSubview(label)
    panel.contentView = content
    panel.alphaValue = 1
    panel.setFrame(NSRect(
      x: visible.midX - width / 2,
      y: visible.minY + visible.width / 8 + height,
      width: width,
      height: height,
    ), display: true)
    panel.orderFrontRegardless()
    return panel
  }
}
