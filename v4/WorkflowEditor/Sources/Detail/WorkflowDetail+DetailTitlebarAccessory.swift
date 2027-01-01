import AppKit
import SwiftUI

/// Hosts the detail controls in the native title bar without adding a tracking separator or an overflow item.
struct DetailTitlebarAccessory<Controls: View>: NSViewRepresentable {
  @ViewBuilder let controls: () -> Controls

  func makeNSView(context _: Context) -> Anchor {
    Anchor(controls: controls())
  }

  func updateNSView(_ anchor: Anchor, context _: Context) {
    anchor.updateControls(controls())
  }

  final class Anchor: NSView {
    private var host: NSHostingView<Controls>?
    private var controls: Controls
    private let accessory = NSTitlebarAccessoryViewController()
    private var attachedWidth: CGFloat = 0
    private var updatePending = false

    init(controls: Controls) {
      self.controls = controls
      super.init(frame: .zero)
      accessory.layoutAttribute = .right
    }

    required init?(coder _: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      scheduleUpdate()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if window !== newWindow, let window,
         let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
        window.removeTitlebarAccessoryViewController(at: index)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      if let host, let window, host.window === window {
        resize(to: newSize.width)
      } else {
        scheduleUpdate()
      }
    }

    func updateControls(_ controls: Controls) {
      self.controls = controls
      scheduleUpdate()
    }

    private func scheduleUpdate() {
      guard !updatePending, window != nil, bounds.width > 0 else { return }

      updatePending = true
      // Creating or updating the title-bar host during a SwiftUI layout re-enters that layout.
      Task { @MainActor [weak self] in
        guard let self else { return }

        updatePending = false
        guard let window, bounds.width > 0 else { return }

        if let host {
          host.rootView = controls
        } else {
          let host = NSHostingView(rootView: controls)
          host.sizingOptions = []
          accessory.view = host
          self.host = host
        }
        resize(to: bounds.width)
        if !window.titlebarAccessoryViewControllers.contains(accessory) {
          window.addTitlebarAccessoryViewController(accessory)
        }
      }
    }

    private func resize(to width: CGFloat) {
      guard let host, width > 0, attachedWidth != width else { return }

      attachedWidth = width
      host.setFrameSize(NSSize(width: width, height: host.frame.height))
    }
  }
}
