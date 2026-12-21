import AppKit

extension NextWindowSmokeFixture {
  static func checkDisplayEdges(_ app: NSApplication, service: String) async -> String {
    let screens = NSScreen.screens
    guard screens.count >= 2 else { return "FAIL: two separate displays are required" }

    var routes: [String] = []
    do {
      for (index, source) in screens.enumerated() {
        let a = source.visibleFrame
        for target in screens.dropFirst(index + 1) {
          let b = target.visibleFrame
          for (outbound, inbound, separated) in [
            ("left", "right", b.maxX <= a.minX), ("right", "left", b.minX >= a.maxX),
            ("up", "down", b.minY >= a.maxY), ("down", "up", b.maxY <= a.minY),
          ] where separated {
            let anchors = edgeWindows(in: source, edge: outbound)
            let targets = edgeWindows(in: target, edge: inbound)
            defer { (anchors + targets).forEach { $0.close() } }
            guard anchors.count == 3, targets.count == 3 else { continue }
            guard anchors.allSatisfy({ $0.screen == source }), targets.allSatisfy({ $0.screen == target }) else {
              return "FAIL: edge windows landed on the wrong display"
            }

            try await verify(from: anchors, to: targets, direction: outbound, app: app, service: service)
            try await verify(from: targets, to: anchors, direction: inbound, app: app, service: service)
            routes
              .append(
                """
                \(source.localizedName) \(NSStringFromRect(a)) ↔ \(target.localizedName) \(NSStringFromRect(b)): \
                \(outbound)/\(inbound), six verified handoffs
                """,
              )
          }
        }
      }
    } catch {
      return "FAIL: \(error); check Accessibility and SpatialFocusSmoke logs"
    }
    return routes.isEmpty ? "FAIL: no usable display pair with room for three windows along both facing edges"
      : "PASS: matched the expected window for each facing-edge handoff\n\(routes.joined(separator: "\n"))"
  }

  private static func edgeWindows(in screen: NSScreen, edge: String) -> [NSWindow] {
    let bounds = screen.visibleFrame.insetBy(dx: 10, dy: 10)
    let verticalEdge = edge == "left" || edge == "right"
    let size = CGSize(width: 320, height: 230)
    guard bounds.width >= size.width, bounds.height >= size.height,
          verticalEdge ? bounds.height >= 3 * size.height : bounds.width >= 3 * size.width else { return [] }

    return (0 ..< 3).map { index in
      let fraction = CGFloat(index) / 2
      let x = verticalEdge
        ? (edge == "left" ? bounds.minX : bounds.maxX - size.width)
        : bounds.minX + fraction * (bounds.width - size.width)
      let y = verticalEdge
        ? bounds.maxY - size.height - fraction * (bounds.height - size.height)
        : (edge == "down" ? bounds.minY : bounds.maxY - size.height)
      let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.setFrame(CGRect(origin: .init(x: x, y: y), size: size), display: false)
      let positions = verticalEdge ? ["top", "middle", "bottom"] : ["left", "middle", "right"]
      window.title = "\(screen.localizedName) \(edge) edge (\(positions[index]))"
      window.orderFrontRegardless()
      return window
    }
  }

  private static func verify(
    from anchors: [NSWindow],
    to targets: [NSWindow],
    direction: String,
    app: NSApplication,
    service: String,
  ) async throws {
    let horizontal = direction == "left" || direction == "right"
    for anchor in anchors {
      anchor.makeKeyAndOrderFront(nil)
      app.activate()
      try await Task.sleep(for: .milliseconds(300))
      guard anchor.isKeyWindow, app.isActive else { throw Failure.fixtureInactive }

      // Compare actual perpendicular coordinates (not the slot labels).
      let center = horizontal ? anchor.frame.midY : anchor.frame.midX
      guard let expected = targets.min(by: {
        let first = horizontal ? $0.frame.midY : $0.frame.midX
        let second = horizontal ? $1.frame.midY : $1.frame.midX
        return abs(center - first) < abs(center - second)
      }) else { throw Failure.fixtureInactive }

      try await expectKeyWindow(
        expected,
        service: service,
        pid: getpid(),
        scenario: "\(anchor.title) → \(expected.title)",
        command: ["--smoke-spatial-focus", String(getpid()), direction],
      )
    }
  }

  static func checkSpatial(_ app: NSApplication, service: String) async -> String {
    guard let screen = NSScreen.main, screen.visibleFrame.width >= 880, screen.visibleFrame.height >= 540 else {
      return "FAIL: spatial fixture requires an 880×540 visible display"
    }

    let fixture = SpatialFixture(app: app, service: service, visible: screen.visibleFrame, full: screen.frame)
    return await fixture.run()
  }

  @MainActor private final class SpatialFixture {
    let app: NSApplication
    let service: String
    let visible: CGRect
    let full: CGRect
    var windows: [NSWindow] = []

    init(app: NSApplication, service: String, visible: CGRect, full: CGRect) {
      self.app = app
      self.service = service
      self.visible = visible
      self.full = full
    }

    func window(_ title: String, x: CGFloat, y: CGFloat, width: CGFloat = 330, height: CGFloat = 235) -> NSWindow {
      let frame = NSRect(x: x, y: y, width: width, height: height)
      let result = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
      result.title = title
      result.isReleasedWhenClosed = false
      result.orderFrontRegardless()
      windows.append(result)
      return result
    }

    func prepare(_ anchor: NSWindow) async throws {
      anchor.makeKeyAndOrderFront(nil)
      app.activate()
      try await Task.sleep(for: .milliseconds(500))
      guard app.isActive, anchor.isKeyWindow else { throw Failure.fixtureInactive }
    }

    let pid = getpid()
    func command(_ name: String) -> [String] { ["--smoke-spatial-focus", String(pid), name] }

    func run() async -> String {
      defer { windows.forEach { $0.close() } }
      do {
        let center = window("Center target", x: full.midX - 165, y: full.midY - 118)
        let corner = window("Quarter behind", x: visible.minX + 10, y: visible.maxY - 265)
        let front = window("Quarter front", x: corner.frame.minX, y: corner.frame.minY)
        try await prepare(front)
        try await expectKeyWindow(center, service: service, pid: pid, scenario: "center", command: command("center"))

        let trace = KeyTrace()
        front.delegate = trace
        corner.delegate = trace
        try await expectKeyWindow(
          corner,
          service: service,
          pid: pid,
          scenario: "repeated quarter",
          command: command("quarter"),
        )
        guard trace.windows == [front.windowNumber, corner.windowNumber] else {
          return """
          FAIL: repeated quarter expected \(front.windowNumber) → \(corner.windowNumber), observed \(trace.windows)
          """
        }

        windows.forEach { $0.orderOut(nil) }

        try await checkAnchors()
        let gridCoverage = try await checkGrid()
        return """
        PASS: center, repeated top-left, and rightward focus from both left anchors to \
        top/middle/bottom\n\(gridCoverage)
        """
      } catch {
        return "FAIL: \(error); check Accessibility and SpatialFocusSmoke logs"
      }
    }

    private func checkAnchors() async throws {
      let taller = window("Tall left anchor", x: visible.minX + 25, y: visible.midY - 170, width: 350, height: 320)
      let shorter = window("Short left anchor", x: visible.minX + 30, y: visible.midY - 35, width: 320, height: 210)
      for (placement, y) in [
        ("top", visible.maxY - 280), ("middle", visible.midY - 120), ("bottom", visible.minY + 20),
      ] {
        let target = window("Right target (\(placement))", x: visible.maxX - 355, y: y)
        for anchor in [taller, shorter] {
          try await prepare(anchor)
          try await expectKeyWindow(
            target,
            service: service,
            pid: pid,
            scenario: "\(anchor.title) → \(target.title)",
            command: command("right"),
          )
        }
        target.orderOut(nil)
      }
      windows.forEach { $0.orderOut(nil) }
    }

    private func checkGrid() async throws -> String {
      guard visible.width >= 1010, visible.height >= 770 else {
        return "SKIP: nine-window grid requires 1010×770 visible points"
      }

      let width = min(350, (visible.width - 80) / 3)
      let height = min(245, (visible.height - 140) / 3)
      let names = [
        "Top left",
        "Top center",
        "Top right",
        "Left",
        "Center",
        "Right",
        "Bottom left",
        "Bottom center",
        "Bottom right",
      ]
      let grid = names.enumerated().map { index, title in
        window(
          "Grid \(title)",
          x: visible.minX + 10 + CGFloat(index % 3) * (visible.width - width - 20) / 2,
          y: visible.maxY - height - 32 - CGFloat(index / 3) * (visible.height - height - 42) / 2,
          width: width,
          height: height,
        )
      }
      try await verifyGrid(grid, names: names)
      grid.forEach { $0.orderOut(nil) }
      return "Grid: clockwise and center spokes passed (16 verified hops)"
    }

    private func verifyGrid(_ grid: [NSWindow], names: [String]) async throws {
      let clockwise = [
        ("right", 1),
        ("right", 2),
        ("down", 5),
        ("down", 8),
        ("left", 7),
        ("left", 6),
        ("up", 3),
        ("right", 4),
      ]
      let spokes = [
        ("left", 3),
        ("right", 4),
        ("up", 1),
        ("down", 4),
        ("right", 5),
        ("left", 4),
        ("down", 7),
        ("up", 4),
      ]
      for (label, start, path) in [("clockwise", 0, clockwise), ("center spokes", 4, spokes)] {
        try await prepare(grid[start])
        var from = start
        for (direction, destination) in path {
          try await expectKeyWindow(
            grid[destination],
            service: service,
            pid: pid,
            scenario: "grid \(label): \(names[from]) → \(names[destination])",
            command: command(direction),
          )
          from = destination
        }
      }
    }
  }

  private final class KeyTrace: NSObject, NSWindowDelegate {
    var windows: [Int] = []

    func windowDidBecomeKey(_ notification: Notification) {
      if let window = notification.object as? NSWindow { windows.append(window.windowNumber) }
    }
  }
}
