import AppKit

/// Disposable receiver for the keyboard activation smoke tests. A local monitor
/// records only events delivered to this app; it never installs a global tap.
@main
@MainActor
struct KeyboardActivationSmokeFixture {
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()

    let first = window("Keyboard Fixture A", at: .init(x: 180, y: 240))
    let second = window("Keyboard Fixture B", at: .init(x: 240, y: 280))
    let focusReporter = FocusReporter()
    first.delegate = focusReporter
    second.delegate = focusReporter
    let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
      let action = event.type == .keyDown ? "down" : "up"
      let repeatSuffix = event.type == .keyDown && event.isARepeat ? " repeat" : ""
      print("\(action) \(event.keyCode)\(repeatSuffix)")
      fflush(nil)
      return event
    }
    first.makeKeyAndOrderFront(nil)
    second.makeKeyAndOrderFront(nil)
    app.activate()
    withExtendedLifetime(focusReporter) { app.run() }

    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
  }

  private final class FocusReporter: NSObject, NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
      if let window = notification.object as? NSWindow {
        print("focus \(window.title)")
        fflush(nil)
      }
    }
  }

  private static func window(_ title: String, at origin: CGPoint) -> NSWindow {
    let window = NSWindow(
      contentRect: CGRect(origin: origin, size: CGSize(width: 420, height: 280)),
      styleMask: [.titled, .closable], backing: .buffered, defer: false,
    )
    window.title = title
    window.isReleasedWhenClosed = false
    let instructions = NSTextField(wrappingLabelWithString: """
    Follow the spoken cue. Run only that check, once.

    Match: Press ⌃⌥Q, then ⌃⌥S within ¾ second.
    Timeout: Hold ⌃⌥Q for two seconds, then release.
    Mismatch: Press ⌃⌥Q, then ⌃⌥W within ¾ second.
    Reload: Hold ⌃⌥Q until cued to release, then press ⌃⌥S.
    App switch: Hold ⌃⌥Q, click the other app, then release and press ⌃⌥S.

    ⌃ = Control    ⌥ = Option
    """)
    instructions.font = .systemFont(ofSize: 15)
    instructions.translatesAutoresizingMaskIntoConstraints = false
    let content = NSView()
    content.addSubview(instructions)
    window.contentView = content
    NSLayoutConstraint.activate([
      instructions.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
      instructions.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
      instructions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
    ])
    return window
  }
}
