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
    let visible = screen.visibleFrame
    let content = notificationView(text, color: color, visible: visible)
    let size = content.frame.size
    panel.contentView = content
    panel.alphaValue = 1
    let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + visible.width / 8 + size.height)
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
    panel.orderFrontRegardless()
    return panel
  }

  private func animateAppearance(of view: NSView, label: NSTextField) {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

    view.wantsLayer = true
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = 0.16
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    view.layer?.add(fade, forKey: "appear")

    // Blur the foreground only, leaving the live glass backdrop intact.
    guard let blur = CIFilter(name: "CIGaussianBlur") else { return }

    label.wantsLayer = true
    blur.name = "soften"
    blur.setValue(0, forKey: kCIInputRadiusKey)
    label.layer?.filters = [blur]
    let sharpen = CABasicAnimation(keyPath: "filters.soften.inputRadius")
    sharpen.fromValue = 6
    sharpen.toValue = 0
    sharpen.duration = 0.24
    sharpen.timingFunction = CAMediaTimingFunction(name: .easeOut)
    label.layer?.add(sharpen, forKey: "sharpen")
  }

  private func notificationView(_ text: String, color: NSColor, visible: NSRect) -> NSView {
    let label = NSTextField(wrappingLabelWithString: text)
    let useGlass: Bool = if #available(macOS 26, *) {
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    } else {
      false
    }
    label.font = .systemFont(ofSize: 18, weight: useGlass ? .medium : .regular)
    label.textColor = .white
    label.alignment = .center
    let width = min(max(128, label.fittingSize.width + 32), visible.width / 2)
    let height = min(
      max(38, label.sizeThatFits(.init(width: width - 32, height: .greatestFiniteMagnitude)).height + 16),
      visible.height / 2,
    )
    let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    label.frame = content.bounds.insetBy(dx: 16, dy: 8)
    content.addSubview(label)
    let radius = min(24, height / 2)
    let tint = color.blended(withFraction: 0.5, of: .black) ?? color
    content.wantsLayer = true
    content.layer?.cornerRadius = radius
    let view: NSView
    if #available(macOS 26, *), useGlass {
      content.layer?.backgroundColor = tint.withAlphaComponent(0.45).cgColor
      content.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
      content.layer?.borderWidth = 1
      let glass = NSGlassEffectView(frame: content.bounds)
      glass.style = .clear
      glass.cornerRadius = radius
      glass.tintColor = color
      glass.contentView = content
      view = glass
    } else {
      content.layer?.backgroundColor = tint.cgColor
      view = content
    }
    animateAppearance(of: view, label: label)
    return view
  }
}
