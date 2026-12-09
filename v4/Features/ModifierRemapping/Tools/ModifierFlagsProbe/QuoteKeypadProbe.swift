import AppKit
import Carbon

@MainActor
enum QuoteKeypadProbe {
  private static let quote = UInt16(kVK_ANSI_Quote)
  private static let escape = UInt16(kVK_Escape)
  private static let control = UInt16(kVK_Control)
  private static let keypadDigits = [
    kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
    kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
  ]
  private static let letterCodes = [
    kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
    kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
    kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
    kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z,
  ]

  private struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  private struct Edge: Equatable {
    let key: UInt16
    let type: NSEvent.EventType
    let repeats: Bool
    let flags: NSEvent.ModifierFlags

    init(_ key: UInt16, _ type: NSEvent.EventType, repeats: Bool = false, flags: NSEvent.ModifierFlags = []) {
      self.key = key
      self.type = type
      self.repeats = repeats
      self.flags = flags
    }

    static func == (lhs: Edge, rhs: Edge) -> Bool {
      lhs.key == rhs.key && lhs.type == rhs.type && lhs.repeats == rhs.repeats
        && lhs.flags.intersection(.deviceIndependentFlagsMask) == rhs.flags.intersection(.deviceIndependentFlagsMask)
    }

    var description: String {
      "keycode=\(key) type=\(type) repeat=\(repeats) flags=0x\(String(flags.rawValue, radix: 16))"
    }
  }

  /// A prefix can be incomplete, valid and complete, or already impossible.
  private static func matches(
    _ seen: [Edge], first: [Edge], repeating: Edge? = nil, last: [Edge] = [],
    requiresRepeat: Bool = false,
  ) -> Bool? {
    guard zip(seen, first).allSatisfy({ $0 == $1 }) else { return false }
    guard seen.count >= first.count else { return nil }

    let rest = seen.dropFirst(first.count)
    let repeats = rest.prefix { $0 == repeating }.count
    let tail = rest.dropFirst(repeats)
    guard tail.count <= last.count, zip(tail, last).allSatisfy({ $0 == $1 }) else { return false }

    if requiresRepeat, repeats == 0 { return tail.isEmpty ? nil : false }
    return tail.count == last.count ? true : nil
  }

  static func run(sourceCode: String, digit: String) throws -> String {
    guard Bundle.main.bundleIdentifier == "org.keyboardcowboy.modifier-tap-hold-probe" else {
      throw Failure(description: "Launch with Tools/run-tap-hold-probe.sh --quote-keypad.")
    }
    guard let source = UInt16(sourceCode), let index = letterCodes.firstIndex(of: Int(source)),
          let number = Int(digit), keypadDigits.indices.contains(number)
    else {
      throw Failure(description: "Expected a decimal ANSI letter keycode and a keypad digit from 0 through 9.")
    }

    let letter = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")[index]
    let target = UInt16(keypadDigits[number])
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()

    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 145),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let parking = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 80),
                           styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    parking.isReleasedWhenClosed = false
    window.title = "Quote → Keypad downstream witness"
    parking.title = "Focus check: release both keys here, then click back"
    let prompt = NSTextField(wrappingLabelWithString: "Click this window to start.")
    prompt.frame = CGRect(x: 20, y: 15, width: 580, height: 112)
    prompt.font = .systemFont(ofSize: 17)
    window.contentView?.addSubview(prompt)
    window.center()
    let wait = ModifierTapHoldProbe.wait
    window.makeKeyAndOrderFront(nil)
    app.activate()
    defer {
      parking.close()
      window.close()
    }
    var interrupted = false
    let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                          object: window, queue: nil)
    { _ in
      MainActor.assumeIsolated { interrupted = true }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    guard wait(.seconds(8), { window.isKeyWindow || interrupted }), window.isKeyWindow, !interrupted else {
      throw Failure(description: "The witness window did not become key.")
    }

    var allowlist: Set<UInt16> = []
    var seen: [Edge] = []
    let edgeLimit = 64
    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
      guard app.isActive, window.isKeyWindow, event.window === window, allowlist.contains(event.keyCode),
            seen.count <= edgeLimit else { return event }

      let cgEvent = event.cgEvent
      let flags = cgEvent.map { NSEvent.ModifierFlags(rawValue: UInt($0.flags.rawValue)) } ?? event.modifierFlags
      let repeats = cgEvent.map { $0.getIntegerValueField(.keyboardEventAutorepeat) != 0 }
        ?? (event.type == .keyDown && event.isARepeat)
      seen.append(Edge(event.keyCode, event.type, repeats: repeats, flags: flags))
      return nil
    }
    guard let monitor else { throw Failure(description: "Could not install the window's event monitor.") }

    defer { NSEvent.removeMonitor(monitor) }
    var report: [String] = []

    func trace() -> String {
      seen.isEmpty ? "(no allowlisted edges)" : seen.map(\.description).joined(separator: "\n")
    }

    func start(_ instruction: String, keys: Set<UInt16>) {
      allowlist = keys
      seen = []
      prompt.stringValue = instruction
    }

    func expect(
      _ stage: String, _ instruction: String, keys: Set<UInt16>,
      first: [Edge], repeating: Edge? = nil, last: [Edge] = [], requiresRepeat: Bool = false,
    ) throws {
      start(instruction, keys: keys)
      var quietSince: ContinuousClock.Instant?
      let finished = wait(.seconds(20)) {
        guard !interrupted, window.isKeyWindow, seen.count <= edgeLimit else { return true }

        switch matches(seen, first: first, repeating: repeating, last: last, requiresRepeat: requiresRepeat) {
        case false?: return true
        case nil: return false
        case true?:
          if quietSince == nil { quietSince = .now }
          return quietSince.map { $0.duration(to: .now) >= .milliseconds(250) } ?? false
        }
      }
      guard finished, !interrupted, window.isKeyWindow, seen.count <= edgeLimit,
            matches(seen, first: first, repeating: repeating, last: last, requiresRepeat: requiresRepeat) == true
      else {
        throw Failure(description: "\(stage) did not match (or the window lost focus/timed out).\n\(trace())")
      }

      report.append("\(stage)\n\(trace())")
    }

    let keypadDown = Edge(target, .keyDown, flags: .numericPad)
    let keypadRepeat = Edge(target, .keyDown, repeats: true, flags: .numericPad)
    let plainLetter = [Edge(source, .keyDown), Edge(source, .keyUp)]
    let layerKeys: Set<UInt16> = [quote, source, target]
    let chordKeys = layerKeys.union([escape, control])
    try expect("Quote tap", "Tap physical Quote once quickly, then wait.", keys: [quote],
               first: [Edge(quote, .keyDown), Edge(quote, .keyUp)])
    try expect("Keypad \(number) down/repeat/up", """
               Hold Quote and press physical ANSI \(letter). Release Quote first, keep holding \(letter) until it repeats,
               then release \(letter). Wait for the next prompt.
               """, keys: layerKeys, first: [keypadDown], repeating: keypadRepeat,
               last: [Edge(target, .keyUp, flags: .numericPad)], requiresRepeat: true)
    try expect("Escape tap", "Tap Escape once quickly, then wait.", keys: [escape, control],
               first: [Edge(escape, .keyDown), Edge(escape, .keyUp)])
    try expect("Escape / Control with Keypad \(number)", """
    Hold Escape until Control engages (wait a second), keep it held, hold Quote, then tap \(letter).
    Release Quote and then Escape.
    """, keys: chordKeys, first: [
      Edge(control, .flagsChanged, flags: .control),
      Edge(target, .keyDown, flags: [.control, .numericPad]),
      Edge(target, .keyUp, flags: [.control, .numericPad]),
      Edge(control, .flagsChanged),
    ])

    start("Hold Quote now. Keep it held until the next prompt.", keys: layerKeys)
    _ = wait(.seconds(3)) { interrupted || !window.isKeyWindow || !seen.isEmpty }
    guard !interrupted, window.isKeyWindow, seen.isEmpty else {
      throw Failure(description: "Quote-only wait was interrupted or delivered an edge.\n\(trace())")
    }

    try expect("Quote-only hold and clean release", "Release Quote now, then tap \(letter) by itself.",
               keys: chordKeys, first: plainLetter)

    parking.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: window.frame.minY - 8))
    parking.orderFront(nil)
    start("""
    Hold Quote and \(letter). Keep both held while you click the window below.
    Release both there, then click back here. Do not type into another app.
    """, keys: layerKeys)
    let left = wait(.seconds(20)) {
      interrupted || !window.isKeyWindow || seen.count > edgeLimit
        || matches(seen, first: [keypadDown], repeating: keypadRepeat) == false
    }
    guard left, !interrupted, parking.isKeyWindow, seen.count <= edgeLimit,
          matches(seen, first: [keypadDown], repeating: keypadRepeat) == true
    else {
      throw Failure(description: "Focus check did not observe a held keypad down before switching windows.\n\(trace())")
    }

    report.append("Focus check before switching\n\(trace())")
    allowlist = []
    guard wait(.seconds(20), { window.isKeyWindow || interrupted }), !interrupted else {
      throw Failure(description: "Focus check timed out waiting for the witness window.")
    }

    parking.orderOut(nil)
    try expect("Focus return: plain letter", "Tap \(letter) by itself now.", keys: chordKeys, first: plainLetter)
    try expect("Focus return: fresh keypad press", "Hold Quote, tap \(letter), then release Quote.",
               keys: chordKeys, first: [keypadDown, Edge(target, .keyUp, flags: .numericPad)])
    return "PASS: Quote → Keypad downstream smoke for ANSI \(letter) → keypad \(number)\n"
      + report.joined(separator: "\n\n")
  }

  static func selfTest() -> Bool {
    let key = UInt16(kVK_ANSI_Keypad1)
    let down = Edge(key, .keyDown, flags: .numericPad)
    let repeated = Edge(key, .keyDown, repeats: true, flags: .numericPad)
    let up = Edge(key, .keyUp, flags: .numericPad)
    func check(_ edges: [Edge]) -> Bool? {
      matches(edges, first: [down], repeating: repeated, last: [up], requiresRepeat: true)
    }
    let passed = check([down]) == nil && check([down, repeated, repeated, up]) == true
      && check([down, up]) == false && check([down, down, up]) == false
      && check([up, repeated, down]) == false && check([down, repeated, up, up]) == false
      && check([Edge(key, .keyDown), repeated, up]) == false
      && check([down, repeated, Edge(key, .keyUp, flags: [.control, .numericPad])]) == false
      && check([Edge(UInt16(kVK_ANSI_1), .keyDown, flags: .numericPad), repeated, up]) == false
    print(passed ? "PASS: Quote → Keypad witness matcher" : "FAIL: Quote → Keypad witness matcher")
    return passed
  }
}
