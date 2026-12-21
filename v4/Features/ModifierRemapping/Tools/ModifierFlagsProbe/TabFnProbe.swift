import AppKit
import Carbon

@MainActor
final class TabFnProbe: NSObject {
  private static let tab = UInt16(kVK_Tab)
  private static let fn = UInt16(kVK_Function)
  private static let a = UInt16(kVK_ANSI_A)
  private static let f1 = UInt16(kVK_F1)

  private struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  private struct Stage {
    static let limit = 32

    let prompt: String
    let keys: Set<UInt16>
    var samples: [String] = []

    mutating func record(key: UInt16, sample: @autoclosure () -> String) {
      guard samples.count < Self.limit, keys.contains(key) else { return }

      samples.append(sample())
    }

    var report: String {
      let trace = samples.isEmpty ? "(no allowlisted events delivered)" : samples.joined(separator: "\n")
      let limitNote = samples.count == Self.limit ? "\n(Sample limit reached.)" : ""
      return "\(prompt)\n\(trace)\(limitNote)"
    }
  }

  private static let stages: [Stage] = [
    Stage(prompt: "Tap physical Tab once.", keys: [tab]),
    Stage(prompt: "Press and release physical Fn/Globe by itself.", keys: [fn]),
    Stage(prompt: "Tap physical ANSI A by itself.", keys: [a]),
    Stage(prompt: "Hold Fn, tap ANSI A, then release Fn.", keys: [fn, a]),
    Stage(prompt: "Tap the physical F1-position key without Fn.", keys: [f1]),
    Stage(prompt: "Hold Fn, tap the same F1-position key, then release Fn.", keys: [fn, f1]),
  ]

  private var advanced = false

  @objc private func next() {
    advanced = true
  }

  static func run() throws -> String {
    guard Bundle.main.bundleIdentifier == "org.keyboardcowboy.modifier-tap-hold-probe" else {
      throw Failure(description: "Launch with Tools/run-tap-hold-probe.sh --tab-fn.")
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()

    let controls = TabFnProbe()
    let (window, prompt) = controls.makeWindow()
    app.activate()
    defer { window.close() }

    func focused() -> Bool { app.isActive && window.isKeyWindow }

    let wait = ModifierTapHoldProbe.wait
    guard wait(.seconds(8), focused) else {
      throw Failure(description: "The witness window did not become key.")
    }

    var stage = stages[0]
    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
      if focused(), event.window === window {
        stage.record(key: event.keyCode, sample: describe(event))
      }
      return event
    }
    guard let monitor else { throw Failure(description: "Could not install the window's event monitor.") }

    defer { NSEvent.removeMonitor(monitor) }

    var report: [String] = []
    for (index, step) in stages.enumerated() {
      stage = step
      controls.advanced = false
      prompt.stringValue = "\(index + 1)/\(stages.count): \(step.prompt)\nRelease all keys, then click Next."
      let finished = wait(.seconds(20)) { controls.advanced || !focused() }
      report.append(stage.report)
      guard finished, focused() else {
        throw Failure(description: "The witness lost focus or timed out.\n\n" + report.joined(separator: "\n\n"))
      }
    }
    return "PASS: Tab / Fn observation completed; inspect the recorded edges.\n\n" + report.joined(separator: "\n\n")
  }

  private func makeWindow() -> (NSWindow, NSTextField) {
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 540, height: 145),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false,
    )
    window.isReleasedWhenClosed = false
    window.title = "Tab / Fn hardware witness"
    let prompt = NSTextField(wrappingLabelWithString: "Click this window to start.")
    prompt.frame = CGRect(x: 20, y: 55, width: 500, height: 75)
    prompt.font = .systemFont(ofSize: 17)
    let button = NSButton(title: "Next", target: self, action: #selector(next))
    button.frame = CGRect(x: 440, y: 15, width: 80, height: 32)
    window.contentView?.addSubview(prompt)
    window.contentView?.addSubview(button)
    window.center()
    window.makeKeyAndOrderFront(nil)
    return (window, prompt)
  }

  private static func describe(_ event: NSEvent) -> String {
    let cgEvent = event.cgEvent
    let flags = cgEvent?.flags ?? CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
    let repeats = cgEvent.map { $0.getIntegerValueField(.keyboardEventAutorepeat) != 0 }
      ?? (event.type == .keyDown && event.isARepeat)
    return "keycode=\(event.keyCode) type=\(event.type) repeat=\(repeats) "
      + "flags=0x\(String(flags.rawValue, radix: 16)) fn=\(flags.contains(.maskSecondaryFn))"
      + " source=\(cgEvent == nil ? "AppKit" : "CGEvent")"
  }

  static func selfTest() -> Bool {
    var stage = stages[3] // Fn + A
    stage.record(key: tab, sample: "unprompted Tab")
    stage.record(key: f1, sample: "unprompted F1")
    let rejectsUnprompted = stage.samples.isEmpty
    stage.record(key: fn, sample: "Fn edge")
    stage.record(key: a, sample: "A edge")
    let acceptsPrompted = stage.samples == ["Fn edge", "A edge"]
    for _ in 0 ..< Stage.limit {
      stage.record(key: a, sample: "A repeat")
    }
    let passed = rejectsUnprompted && acceptsPrompted && stage.samples.count == Stage.limit
    print(
      passed ? "PASS: Tab / Fn witness allowlist and sample limit" :
        "FAIL: Tab / Fn witness allowlist or sample limit",
    )
    return passed
  }
}
