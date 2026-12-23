import AppKit

// Standard AppKit objects only. Activation requires the separate foreground test.
@main
@MainActor
private final class StandardFixture: NSObject {
  private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                                styleMask: .titled, backing: .buffered, defer: false)
  private let bar = NSMenu()
  private let file = NSMenuItem(title: "Fixture Actions", action: nil, keyEquivalent: "")
  private var presses: UInt8 = 0

  private func install() {
    window.title = "Fixture window"
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.animationBehavior = .none
    window.collectionBehavior = [.transient, .ignoresCycle]
    window.orderBack(nil)
    let app = bar.addItem(withTitle: "App", action: nil, keyEquivalent: "")
    app.submenu = NSMenu(title: "App")
    bar.addItem(file)
    NSApp.mainMenu = bar
    precondition(NSApp.windows.contains { $0 === window } && window.windowNumber > 0)
    replace()
  }

  private func replace() {
    let menu = NSMenu(title: "Fixture Actions")
    menu.autoenablesItems = false
    let item = menu.addItem(withTitle: "Enter", action: #selector(enter), keyEquivalent: "")
    item.target = self
    file.submenu = menu
    precondition(window.accessibilityRole() == .window && menu.accessibilityRole() == .menu)
    precondition(item.accessibilityRole() == .menuItem && item.menu === menu)
  }

  @objc private func enter(_ sender: NSMenuItem) {
    guard sender === file.submenu?.items.first else { return }

    presses += 1
    file.submenu?.removeAllItems()
  }

  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let fixture = StandardFixture()
    fixture.install()
    withUnsafeBytes(of: CGWindowID(fixture.window.windowNumber)) {
      FileHandle.standardOutput.write(Data($0))
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 15) { exit(2) }
    DispatchQueue.global().async {
      while let command = readLine() {
        DispatchQueue.main.async {
          if command == "activate" {
            precondition(app.setActivationPolicy(.regular))
            fixture.window.alphaValue = 1
            fixture.window.center()
            fixture.window.makeKeyAndOrderFront(nil)
            app.activate()
          }
          if command == "active" {
            let window = fixture.window
            let active = app.isActive && app.activationPolicy() == .regular && window.isKeyWindow &&
              window.isVisible && window.isOnActiveSpace && window.occlusionState.contains(.visible)
            FileHandle.standardOutput.write(Data([active ? 1 : 0]))
            return
          }
          if command == "hide" {
            fixture.window.orderOut(nil)
            precondition(!fixture.window.isVisible)
          }
          if command == "show" {
            fixture.window.alphaValue = 0.01
            fixture.window.orderBack(nil)
            precondition(fixture.window.isVisible && fixture.window.isOnActiveSpace)
          }
          if command == "replace" { fixture.replace() }
          if command == "dismiss" { fixture.file.submenu?.removeAllItems() }
          FileHandle.standardOutput.write(Data([fixture.presses]))
        }
      }
      exit(0)
    }
    app.run()
  }
}
