import AccessibilitySystem
import AppKit
import ApplicationServices
import Testing
import WindowFeature

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["KC_FILL_SMOKE_FIXTURE"] != nil))
func `live fill timing`() async throws {
  try #require(AXIsProcessTrusted(), "Grant Accessibility to the runner before using the live probe.")
  let fixturePath = try #require(ProcessInfo.processInfo.environment["KC_FILL_SMOKE_FIXTURE"])
  let screens = NSScreen.screens
  let primary = try #require(screens.first)
  let secondary = ProcessInfo.processInfo.environment["KC_FILL_SMOKE_DISPLAY"] == "secondary"
  let screen = try #require(secondary ? screens.dropFirst().first : primary, "Connect a non-mirrored second display.")
  let key = NSDeviceDescriptionKey("NSScreenNumber")
  let displayID = try #require(screen.deviceDescription[key] as? NSNumber).uint32Value
  let area = screen.visibleFrame.insetBy(dx: 28, dy: 28)
  let target = CGRect(x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height)
  let displayBounds = CGRect(
    x: screen.frame.minX,
    y: primary.frame.maxY - screen.frame.maxY,
    width: screen.frame.width,
    height: screen.frame.height,
  )
  try #require(target.width > 800 && target.height > 600, "Use a display with room to exercise the size constraint.")
  print("Fill display: \(displayID), AX bounds=\(displayBounds)")

  let fixture = FillFixture(
    target: target,
    fixturePath: fixturePath,
    displayID: displayID,
    displayBounds: displayBounds,
  )
  if !secondary {
    for delay in [0, 25, 50, 100, 200, 500] {
      try await fixture.probe(delay: delay, constrained: false)
    }
    try await fixture.probe(delay: 500, constrained: true)
  }
  for constrained in [false, true] {
    try await fixture.probe(delay: nil, constrained: constrained)
  }
  try await fixture.probe(delay: nil, constrained: false, switchFocus: true)
}

@MainActor private struct FillFixture {
  let target: CGRect
  let fixturePath: String
  let displayID: UInt32
  let displayBounds: CGRect

  func probe(delay: Int?, constrained: Bool, switchFocus: Bool = false) async throws {
    let windowNumberFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: windowNumberFile) }
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    let mode = switchFocus ? "switch-focus" : constrained ? "constrained" : "resizable"
    config.arguments = [mode, windowNumberFile.path, String(displayID)]
    let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: fixturePath), configuration: config)
    defer { app.terminate() }
    let pid = app.processIdentifier
    let client = AccessibilitySystem.Client()
    try await Task.sleep(for: .milliseconds(500))
    let ids = try String(contentsOf: windowNumberFile, encoding: .utf8)
      .split(separator: " ")
      .compactMap { CGWindowID($0) }
    let windowID = try #require(ids.first)
    try #require(windowID != kCGNullWindowID)
    let run = FillRun(pid: pid, client: client, windowID: windowID, target: target, displayBounds: displayBounds)
    try await run.measure(delay: delay, constrained: constrained, switchFocus: switchFocus, ids: ids)
  }
}

@MainActor private struct FillRun {
  let pid: pid_t
  let client: AccessibilitySystem.Client
  let windowID: CGWindowID
  let target: CGRect
  let displayBounds: CGRect
  func step(_ action: String) async throws -> CGRect {
    try Task.checkCancellation()
    try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Keep the fixture frontmost.")
    return try await client.withApplication(processIdentifier: pid) { session in
      let window = try #require(try session.focusedWindow())
      try #require(try session.read(.title, of: window) == "Window Management Fill Fixture")
      switch action {
      case "position": try session.write(.position, value: target.origin, to: window)
      case "size": try session.write(.size, value: target.size, to: window)
      default: break
      }
      return try session.frame(of: window)
    }
  }

  func measure(delay: Int?, constrained: Bool, switchFocus: Bool, ids: [CGWindowID]) async throws {
    let before = try await step("read")
    try #require(abs(before.width - 420) <= 1, "Fixture has an unexpected starting width. Check tiling rules.")
    try #require(displayBounds.contains(before), "Fixture did not start on the selected display.")
    if delay == nil, !constrained, !switchFocus {
      try await roundTrips(before)
    }
    let expected = constrained ? CGRect(origin: target.origin, size: CGSize(width: 800, height: 600)) : target
    guard let delay else {
      let replacement = switchFocus ? try #require(ids.dropFirst().first) : nil
      try await verifyFill(before: before, expected: expected, replacement: replacement, constrained: constrained)
      return
    }

    let moved = try await step("position")
    if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
    let compositor = compositorFrame(windowID: windowID, pid: pid)
    let resized = try await step("size")
    try await Task.sleep(for: .milliseconds(500))
    let settled = try await step("read")
    let matched = matchesFrame(settled, expected)
    print(
      """
      Fill \(delay) ms\(constrained ? " constrained" : ""): before=\(before) moved=\(moved) \
      CG-before-resize=\(String(describing: compositor)) resized=\(resized) settled=\(settled) expected=\(expected) \
      matched=\(matched)
      """,
    )
    if delay == 500 { #expect(matched, "The paced control should reach the expected frame.") }
  }

  private func roundTrips(_ before: CGRect) async throws {
    try await verifyCenterToggle(
      pid: pid,
      windowID: windowID,
      original: before,
      display: .init(bounds: displayBounds, visibleBounds: target.insetBy(dx: -28, dy: -28)),
      client: client,
    )
    try await verifyResizeRoundTrip(pid: pid, windowID: windowID, original: step("read"), client: client)
    try await verifyDisplayRoundTrip(
      pid: pid,
      windowID: windowID,
      start: displayBounds,
      size: before.size,
      client: client,
    )
    try await verifyFillRestore(pid: pid, windowID: windowID, target: target, bounds: displayBounds, client: client)
    let afterTransfer = try await step("read")
    try await verifyEdgeShrink(
      pid: pid,
      windowID: windowID,
      area: target.insetBy(dx: -28, dy: -28),
      size: afterTransfer.size,
      client: client,
    )
    try await verifyFillRestore(
      pid: pid,
      windowID: windowID,
      target: target,
      bounds: displayBounds,
      client: client,
      toggle: true,
    )
  }

  private func verifyFill(before: CGRect, expected: CGRect, replacement: CGWindowID?, constrained: Bool) async throws {
    let replacementBefore = replacement.flatMap { compositorFrame(windowID: $0, pid: pid) }
    let start = ContinuousClock.now
    let outcome = try await WindowManagement.fillFocusedWindow(
      in: pid, displays: [.init(bounds: displayBounds, visibleBounds: target)], using: client,
    )
    let elapsed = ContinuousClock.now - start
    try await Task.sleep(for: .milliseconds(500))
    let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
    if let replacement {
      let focused = try await client.withApplication(processIdentifier: pid) { session -> CGWindowID? in
        guard let window = try session.focusedWindow() else { return nil }

        return try session.windowIDCandidate(for: window)
      }
      #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
      #expect(focused == replacement)
      #expect(outcome == nil)
      #expect(matchesFrame(settled, CGRect(origin: target.origin, size: before.size)))
      let otherBefore = try #require(replacementBefore)
      let otherAfter = try #require(compositorFrame(windowID: replacement, pid: pid))
      #expect(matchesFrame(otherAfter, otherBefore))
      print("Fill focus switch: original moved without resizing; replacement unchanged")
      return
    }
    let result = try #require(outcome)
    #expect(result.requested == target)
    #expect(matchesFrame(result.observed, expected))
    #expect(matchesFrame(settled, expected))
    print(
      """
      Fill after \(elapsed)\(constrained ? " constrained" : ""): observed=\(result.observed) CG-settled=\(settled) \
      expected=\(expected)
      """,
    )

    try await verifyMove(expected)
    if !constrained { try await verifyAnchor() }
  }

  private func verifyMove(_ expected: CGRect) async throws {
    let moved = try #require(try await WindowManagement.moveFocusedWindow(
      in: pid, direction: .bottomTrailing, distance: 14,
      constraint: .visibleArea(displays: [.init(
        bounds: displayBounds,
        visibleBounds: target.insetBy(dx: -28, dy: -28),
      )]),
      using: client,
    ))
    let expectedMove = expected.offsetBy(dx: 14, dy: 14)
    #expect(matchesFrame(moved.requested, expectedMove))
    #expect(matchesFrame(moved.observed, expectedMove))
    try await Task.sleep(for: .milliseconds(500))
    let settledMove = try #require(compositorFrame(windowID: windowID, pid: pid))
    #expect(matchesFrame(settledMove, expectedMove))
    print("Directional Move: CG-settled=\(settledMove) expected=\(expectedMove)")
  }

  private func verifyAnchor() async throws {
    let display = WindowManagement.Display(bounds: displayBounds, visibleBounds: target.insetBy(dx: -28, dy: -28))
    let anchor = try #require(try await WindowManagement.anchorFocusedWindow(
      in: pid, direction: .bottomTrailing, displays: [display],
      padding: 28, using: client,
    ))
    let width = (target.width * 2 / 3).rounded()
    let height = (target.height * 2 / 3).rounded()
    let expectedAnchor = CGRect(x: target.maxX - width, y: target.maxY - height, width: width, height: height)
    try await Task.sleep(for: .milliseconds(500))
    let settledAnchor = try #require(compositorFrame(windowID: windowID, pid: pid))
    print(
      """
      Anchor: requested=\(anchor.requested) AX=\(anchor.observed) CG-settled=\(settledAnchor) \
      expected=\(expectedAnchor)
      """,
    )
    #expect(matchesFrame(anchor.requested, expectedAnchor))
    try #require(matchesFrame(settledAnchor, expectedAnchor))
    for scale in [CGFloat(1) / 3, 0.5, CGFloat(2) / 3] {
      let next = try #require(try await WindowManagement.anchorFocusedWindow(
        in: pid, direction: .bottomTrailing, displays: [display],
        padding: 28, mode: .cycle, using: client,
      ))
      let width = (target.width * scale).rounded()
      let height = (target.height * scale).rounded()
      let expectedNext = CGRect(x: target.maxX - width, y: target.maxY - height, width: width, height: height)
      try await Task.sleep(for: .milliseconds(500))
      let settledNext = try #require(compositorFrame(windowID: windowID, pid: pid))
      print("Anchor cycle: requested=\(next.requested) CG-settled=\(settledNext)")
      #expect(matchesFrame(next.requested, expectedNext))
      try #require(matchesFrame(settledNext, expectedNext))
    }
    try await verifyAnchorMinimum(
      pid: pid,
      windowID: windowID,
      bounds: displayBounds,
      origin: target.origin,
      client: client,
    )
  }
}
