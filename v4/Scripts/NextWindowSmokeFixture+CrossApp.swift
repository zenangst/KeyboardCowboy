import AppKit

extension NextWindowSmokeFixture {
  private static func crossAppWindow(
    _ title: String, at origin: CGPoint, size: CGSize = CGSize(width: 330, height: 220),
  ) -> NSWindow {
    let window = NSWindow(
      contentRect: CGRect(origin: origin, size: size),
      styleMask: [.titled, .closable, .miniaturizable],
      backing: .buffered,
      defer: false,
    )
    window.title = title
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    return window
  }

  private final class PeerKeyReporter: NSObject, NSWindowDelegate {
    let state: URL
    let trace: URL
    var onKey: ((NSWindow) -> Void)?

    init(state: URL, trace: URL? = nil) {
      self.state = state
      self.trace = trace ?? state.appendingPathExtension("trace")
    }

    func windowDidBecomeKey(_ notification: Notification) {
      guard let window = notification.object as? NSWindow else { return }

      try? window.title.write(to: state, atomically: true, encoding: .utf8)
      let previous = (try? String(contentsOf: trace, encoding: .utf8)) ?? ""
      try? (previous + window.title + "\n").write(to: trace, atomically: true, encoding: .utf8)
      onKey?(window)
    }
  }

  static func runPeer(state: URL, origin: CGPoint, owner: pid_t) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let target = crossAppWindow("Peer target", at: origin)
    let decoy = crossAppWindow("Peer decoy", at: CGPoint(x: origin.x, y: origin.y + 270))
    let reporter = PeerKeyReporter(state: state)
    target.delegate = reporter
    decoy.delegate = reporter
    decoy.makeKeyAndOrderFront(nil)
    app.activate()
    Task { @MainActor in
      for _ in 0 ..< 20 {
        if app.isActive, decoy.isKeyWindow, let fixture = NSRunningApplication(processIdentifier: owner) {
          // Cooperate only during setup. The two Service hops must work unaided.
          app.yieldActivation(to: fixture)
          try? "ready".write(to: state.appendingPathExtension("ready"), atomically: true, encoding: .utf8)
          return
        }
        do {
          try await Task.sleep(for: .milliseconds(100))
        } catch {
          return
        }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 155) { app.terminate(nil) }
    withExtendedLifetime((target, decoy, reporter)) { app.run() }
  }

  static func checkCrossApp(
    _ app: NSApplication,
    service: String,
    directory: URL,
    mode: String?,
  ) async -> String {
    guard let screen = NSScreen.main, screen.visibleFrame.width >= 920, screen.visibleFrame.height >= 590 else {
      return "FAIL: cross-app fixture requires a 920×590 visible display"
    }

    let visible = screen.visibleFrame
    let stack = mode == "stack"
    let origin = stack ? CGPoint(x: visible.minX + visible.width / 7, y: visible.minY + visible.height / 5)
      : CGPoint(x: visible.minX + 45, y: visible.minY + 45)
    // Open the rear member before launching the peer, then bring only the anchor forward.
    let rear = stack ? crossAppWindow("Fixture rear", at: origin, size: CGSize(width: 260, height: 180)) : nil
    let anchor = crossAppWindow("Fixture anchor", at: origin)
    defer {
      if rear?.isVisible == true { rear?.close() }
      anchor.close()
    }
    let state = directory.appendingPathComponent("peer-key")
    let peerURL = directory.appendingPathComponent("Next Window Peer.app")
    let options = NSWorkspace.OpenConfiguration()
    options.createsNewApplicationInstance = true
    options.arguments = [
      "--peer", state.path, String(Double(origin.x + (stack ? 40 : 470))), String(Double(origin.y)), String(getpid()),
    ]
    func peerKey() -> String? { try? String(contentsOf: state, encoding: .utf8) }
    do {
      let peer = try await NSWorkspace.shared.openApplication(at: peerURL, configuration: options)
      defer { _ = peer.terminate() }
      guard try await waitForFocus({
        NSWorkspace.shared.frontmostApplication == peer && peerKey() == "Peer decoy"
          && FileManager.default.fileExists(atPath: state.appendingPathExtension("ready").path)
      })
      else { return "FAIL: peer decoy did not become key during setup" }

      anchor.makeKeyAndOrderFront(nil)
      _ = NSRunningApplication.current.activate(from: peer)
      guard try await waitForFocus({ app.isActive && anchor.isKeyWindow }) else { throw Failure.fixtureInactive }

      let session = CrossAppSession(app: app, service: service, directory: directory, peer: peer, anchor: anchor)
      if let rear { return try await session.checkStack(rear) }
      if let mode { return try await session.checkRing(mode, origin: origin) }
      return try await session.checkDirection()
    } catch {
      return "FAIL: \(error); check Accessibility and SpatialFocusSmoke logs"
    }
  }

  private static func waitForFocus(_ predicate: () -> Bool) async throws -> Bool {
    for _ in 0 ..< 20 {
      if predicate() { return true }
      try await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  @MainActor private struct CrossAppSession {
    let app: NSApplication
    let service: String
    let directory: URL
    let peer: NSRunningApplication
    let anchor: NSWindow
    var state: URL { directory.appendingPathComponent("peer-key") }
    var a: String { String(getpid()) }
    var b: String { String(peer.processIdentifier) }
    func peerKey() -> String? { try? String(contentsOf: state, encoding: .utf8) }

    func checkStack(_ rear: NSWindow) async throws -> String {
      let trace = state.appendingPathExtension("trace")
      try "".write(to: trace, atomically: true, encoding: .utf8)
      let reporter = PeerKeyReporter(state: directory.appendingPathComponent("anchor-key"), trace: trace)
      anchor.delegate = reporter
      rear.delegate = reporter
      var anchorVisits = 0
      reporter.onKey = { window in
        guard window === anchor else { return }

        anchorVisits += 1
        if anchorVisits == 2 { rear.close() }
      }
      defer {
        anchor.delegate = nil
        rear.delegate = nil
      }
      try await launchService(service, command: ["--smoke-spatial-focus", a, "stack", b])
      let observed = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n").map(String.init)
      guard observed == [
        "Peer target",
        "Fixture rear",
        "Fixture anchor",
        "Fixture rear",
        "Fixture anchor",
        "Peer target",
        "Fixture anchor",
      ],
        !rear.isVisible, app.isActive, anchor.isKeyWindow
      else {
        return "FAIL: unexpected stack key trace: \(observed); rear closed: \(!rear.isVisible)"
      }

      return "PASS: cross-app stack included the compact window, wrapped both ways, and skipped it after closing"
    }

    func checkRing(_ mode: String, origin: CGPoint) async throws -> String {
      let minimized = crossAppWindow("Minimized decoy", at: CGPoint(x: origin.x, y: origin.y + 270))
      defer { minimized.close() }
      minimized.miniaturize(nil)
      guard try await waitForFocus({ minimized.isMiniaturized && app.isActive && anchor.isKeyWindow })
      else { return "FAIL: could not prepare a minimized decoy without changing anchor" }

      let trace = state.appendingPathExtension("trace")
      try "".write(to: trace, atomically: true, encoding: .utf8)
      let anchorState = directory.appendingPathComponent("anchor-key")
      let reporter = PeerKeyReporter(state: anchorState, trace: trace)
      anchor.delegate = reporter
      defer { anchor.delegate = nil }
      try await launchService(service, command: ["--smoke-spatial-focus", a, mode, b])
      if mode == "space-switch" {
        // AX's focused window can be readable before AppKit delivers the key event.
        guard try await waitForFocus({ NSWorkspace.shared.frontmostApplication == peer && peerKey() == "Peer target"
        })
        else {
          let observed = (try? String(contentsOf: trace, encoding: .utf8)) ?? ""
          return """
          FAIL: Peer target did not settle as key after returning; last peer key: \(peerKey() ?? "none"); trace: \
          \(observed.debugDescription)
          """
        }
      }
      let observed = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n").map(String.init)
      return ringResult(mode, observed: observed, minimized: minimized)
    }

    private func ringResult(_ mode: String, observed: [String], minimized: NSWindow) -> String {
      if mode == "space-switch" {
        // Returning to the original Space can deliver another key event for the anchor.
        let distinct = observed.enumerated().compactMap { index, title in
          index == 0 || title != observed[index - 1] ? title : nil
        }
        guard distinct == ["Peer decoy", "Fixture anchor", "Peer target"],
              NSWorkspace.shared.frontmostApplication == peer, peerKey() == "Peer target",
              minimized.isMiniaturized
        else {
          return """
          FAIL: unexpected Space-switch key trace: \(observed); expected Previous to land on Peer target after reset
          """
        }

        return "PASS: returning to the original Space rebuilt the ring and Previous focused Peer target"
      }
      guard observed == ["Peer decoy", "Peer target", "Fixture anchor", "Peer target", "Peer decoy"],
            NSWorkspace.shared.frontmostApplication == peer, peerKey() == "Peer decoy",
            minimized.isMiniaturized
      else {
        return "FAIL: unexpected ring trace: \(observed); decoy still minimized: \(minimized.isMiniaturized)"
      }

      return """
      PASS: current-Space ring verified five key-window hops in both directions across apps, including wrap and \
      minimized-window exclusion
      """
    }

    func checkDirection() async throws -> String {
      try await launchService(service, command: ["--smoke-spatial-focus", a, "right", b])
      guard try await waitForFocus({ NSWorkspace.shared.frontmostApplication == peer && peerKey() == "Peer target" })
      else { return "FAIL: Right did not focus Peer target; last peer key window: \(peerKey() ?? "none")" }

      try await launchService(service, command: ["--smoke-spatial-focus", b, "left", a])
      guard try await waitForFocus({ app.isActive && anchor.isKeyWindow }) else {
        return "FAIL: Left did not return to Fixture anchor"
      }

      return "PASS: cross-app Right focused Peer target instead of the decoy; Left returned to Fixture anchor"
    }
  }
}
