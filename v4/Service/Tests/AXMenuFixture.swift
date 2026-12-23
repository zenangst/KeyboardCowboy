import AppKit

// Nonactivating child. AXPress is a cooperative receipt check, not a generic application action.
@MainActor
private final class Fixture: NSApplication {
  private let commands = NSMenu()
  private var pending: (event: NSEvent, id: String)?
  private var receipt = ""
  private weak var armed: NSMenuItem?
  private var presses: UInt8 = 0

  override func accessibilityTitle() -> String? { receipt.isEmpty ? "dismissed" : receipt }

  override func accessibilityPerformPress() -> Bool {
    let candidate = armed
    armed = nil
    guard let item = candidate, item === commands.items.first, commands.items.count == 1,
          item.menu === commands, item.target === self, item.isEnabled,
          item.accessibilityRole() == .menuItem, item.accessibilityTitle() == "Enter",
          item.accessibilityIdentifier() == "fixture.enter" else { return false }

    commands.performActionForItem(at: 0)
    return true
  }

  @objc private func enter(_ sender: NSMenuItem) {
    guard sender === commands.items.first else { return }

    presses += 1
    dismiss()
  }

  private func dismiss() {
    armed = nil
    receipt = ""
    commands.removeAllItems()
  }

  private func open(_ click: String) {
    dismiss()
    commands.autoenablesItems = false
    let item = commands.addItem(withTitle: "Enter", action: #selector(enter), keyEquivalent: "")
    item.target = self
    item.setAccessibilityIdentifier("fixture.enter")
    receipt = click + ":" + UUID().uuidString
  }

  override func rightMouseDown(with event: NSEvent) {
    guard event.type == .rightMouseDown, let click = pending, event === click.event else { return }

    pending = nil
    open(click.id)
  }

  func receive(_ input: String) {
    if let id = UUID(uuidString: input), let event = NSEvent.mouseEvent(
      with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1,
    ) {
      pending = (event, id.uuidString)
      rightMouseDown(with: event)
    } else if input == "dismiss" {
      dismiss()
    } else if input == "unrelated" {
      open(UUID().uuidString)
    } else if input == "replace", let click = receipt.split(separator: ":").first {
      open(String(click))
    } else if input == "disable" {
      commands.items.first?.isEnabled = false
    } else if input == "disarm" {
      armed = nil
    } else if input == "late" {
      _ = accessibilityPerformPress()
    } else if input == "arm:" + receipt, !receipt.isEmpty {
      armed = commands.items.first
    }
    FileHandle.standardOutput.write(Data([presses]))
  }
}

@main
private enum Main {
  @MainActor static func main() {
    guard let app = Fixture.shared as? Fixture else { exit(1) }

    app.setActivationPolicy(.prohibited)
    DispatchQueue.global().asyncAfter(deadline: .now() + 15) { exit(2) }
    DispatchQueue.global().async {
      while let input = readLine() {
        DispatchQueue.main.async { app.receive(input) }
      }
      exit(0)
    }
    app.run()
  }
}
