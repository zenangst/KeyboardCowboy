import AccessibilitySystem
import AppKit
import ApplicationServices
import Testing
import WindowFeature

@MainActor
func verifyAnchorMinimum(
  pid: pid_t, windowID: CGWindowID, bounds: CGRect, origin: CGPoint, client: AccessibilitySystem.Client,
) async throws {
  let area = CGRect(origin: origin, size: CGSize(width: 900, height: 400))
  let display = WindowManagement.Display(bounds: bounds, visibleBounds: area)
  // The one-third height (133) would otherwise be clamped by AppKit.
  for (mode, height) in [(WindowManagement.AnchorMode.nearest, 267), (.cycle, 150), (.cycle, 200)] {
    let result = try #require(try await WindowManagement.anchorFocusedWindow(
      in: pid, direction: .top, displays: [display], mode: mode, minimumSize: CGSize(width: 200, height: 150),
      using: client,
    ))
    let expected = CGRect(origin: origin, size: CGSize(width: 900, height: height))
    try await Task.sleep(for: .milliseconds(500))
    let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
    print("Anchor known minimum: requested=\(result.requested) AX=\(result.observed) CG-settled=\(settled)")
    #expect(matchesFrame(result.requested, expected))
    #expect(matchesFrame(result.observed, expected))
    try #require(matchesFrame(settled, expected))
  }
  var repeats = WindowManagement.AnchorRepeatSession()
  let command = UUID()
  for (index, size) in [(200, 200), (267, 267), (133, 150), (200, 200), (200, 200)].enumerated() {
    let (requested, observed) = size
    if index == 4 { repeats.reset() }
    let result = try #require(try await repeats.anchor(
      commandID: command, isRepeat: index != 0, in: pid, direction: .top, displays: [display], using: client,
    ))
    try await Task.sleep(for: .milliseconds(350))
    let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
    let expected = CGRect(origin: origin, size: CGSize(width: 900, height: observed))
    print("Anchor repeat session: requested=\(result.requested) AX=\(result.observed) CG-settled=\(settled)")
    #expect(result.requested.height == CGFloat(requested))
    try #require(matchesFrame(settled, expected))
  }
}

@MainActor
func verifyCenterToggle(
  pid: pid_t, windowID: CGWindowID, original: CGRect, display: WindowManagement.Display,
  client: AccessibilitySystem.Client,
) async throws {
  let first = try await WindowManagement.toggleFocusedWindowCenter(in: pid, displays: [display], using: client)
  guard case let .centered(frame, restorePoint)? = first else {
    Issue.record("First Center toggle did not center")
    return
  }

  let point = try #require(restorePoint)
  try await Task.sleep(for: .milliseconds(500))
  let centered = try #require(compositorFrame(windowID: windowID, pid: pid))
  let expected = CGRect(
    x: display.visibleBounds.midX - original.width / 2,
    y: display.visibleBounds.midY - original.height / 2,
    width: original.width,
    height: original.height,
  )
  #expect(matchesFrame(frame.requested, expected))
  try #require(matchesFrame(centered, expected))
  let second = try await WindowManagement.toggleFocusedWindowCenter(
    in: pid, displays: [display], restoringFrom: point, using: client,
  )
  guard case let .restored(restored)? = second else {
    try #require(
      Bool(false),
      "Second Center toggle did not restore: first=\(frame) CG=\(centered) second=\(String(describing: second))",
    )
    return
  }

  try await Task.sleep(for: .milliseconds(500))
  let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
  #expect(restored.requested == original)
  try #require(matchesFrame(settled, original))
  print("Center Toggle: centered=\(centered) restored=\(settled)")
}

@MainActor
func verifyResizeRoundTrip(
  pid: pid_t, windowID: CGWindowID, original: CGRect, client: AccessibilitySystem.Client,
) async throws {
  let grow = CGRect(
    x: original.minX - 40,
    y: original.minY - 40,
    width: original.width + 40,
    height: original.height + 40,
  )
  for (change, expected) in [(WindowManagement.ResizeChange.grow, grow), (.shrink, original)] {
    let result = try #require(try await WindowManagement.resizeFocusedWindow(
      in: pid, change: change, direction: .topLeading, distance: 40, using: client,
    ))
    try await Task.sleep(for: .milliseconds(500))
    let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
    #expect(matchesFrame(result.requested, expected))
    try #require(matchesFrame(settled, expected))
    print("Directional Resize \(change): CG-settled=\(settled) expected=\(expected)")
  }
}

@MainActor
func verifyFillRestore(
  pid: pid_t, windowID: CGWindowID, target: CGRect, bounds: CGRect, client: AccessibilitySystem.Client,
  toggle: Bool = false,
) async throws {
  let displays = [WindowManagement.Display(bounds: bounds, visibleBounds: target)]
  guard let (filled, point) = try await recordFill(pid: pid, displays: displays, client: client, toggle: toggle) else {
    return
  }

  try await Task.sleep(for: .milliseconds(500))
  let settledFill = try #require(compositorFrame(windowID: windowID, pid: pid))
  try #require(matchesFrame(settledFill, target))
  let restored: WindowManagement.FrameResult
  if toggle {
    let result = try await WindowManagement.toggleFocusedWindowFill(
      in: pid,
      displays: displays,
      restoringFrom: point,
      using: client,
    )
    guard case let .restored(frame)? = result else {
      Issue.record("Second Fill toggle did not restore")
      return
    }

    restored = frame
  } else {
    restored = try #require(try await WindowManagement.restoreFocusedWindow(
      from: point,
      displays: displays,
      using: client,
    ))
  }
  try await Task.sleep(for: .milliseconds(500))
  let settledRestore = try #require(compositorFrame(windowID: windowID, pid: pid))
  print(
    "Fill Restore: filled=\(settledFill) requested=\(restored.requested) AX=\(restored.observed) CG=\(settledRestore)",
  )
  #expect(restored.requested == filled.original)
  try #require(matchesFrame(settledRestore, filled.original))
  let reused = try await WindowManagement.restoreFocusedWindow(from: point, displays: displays, using: client)
  #expect(reused == nil)
}

@MainActor private func recordFill(
  pid: pid_t, displays: [WindowManagement.Display], client: AccessibilitySystem.Client, toggle: Bool,
) async throws -> (WindowManagement.FrameResult, WindowManagement.FillRestorePoint)? {
  let filled: WindowManagement.FrameResult
  let point: WindowManagement.FillRestorePoint
  if toggle {
    let result = try await WindowManagement.toggleFocusedWindowFill(in: pid, displays: displays, using: client)
    guard case let .filled(frame, restorePoint)? = result else {
      Issue.record("First Fill toggle did not fill")
      return nil
    }

    filled = frame
    point = try #require(restorePoint)
  } else {
    let result = try #require(try await WindowManagement.fillFocusedWindowRecordingRestore(
      in: pid,
      displays: displays,
      using: client,
    ))
    filled = result.frame
    point = try #require(result.restorePoint)
  }
  return (filled, point)
}

@MainActor
func verifyEdgeShrink(
  pid: pid_t, windowID: CGWindowID, area: CGRect, size: CGSize, client: AccessibilitySystem.Client,
) async throws {
  let start = CGRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height)
  try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Keep the fixture frontmost.")
  try await client.withApplication(processIdentifier: pid) { session in
    let window = try #require(try session.focusedWindow())
    let focusedID = try session.windowIDCandidate(for: window)
    try #require(focusedID == windowID)
    try session.write(.position, value: start.origin, to: window)
  }
  try await Task.sleep(for: .milliseconds(500))
  try #require(compositorFrame(windowID: windowID, pid: pid).map { matchesFrame($0, start) } == true)

  let edge = try #require(try await WindowManagement.resizeFocusedWindow(
    in: pid, change: .shrink, direction: .topLeading, distance: 40, using: client,
  ))
  let smaller = CGRect(x: start.minX + 40, y: start.minY + 40, width: size.width - 40, height: size.height - 40)
  try await Task.sleep(for: .milliseconds(500))
  let settledEdge = try #require(compositorFrame(windowID: windowID, pid: pid))
  #expect(matchesFrame(edge.requested, smaller))
  print("Edge Shrink: CG-settled=\(settledEdge) expected=\(smaller)")
  try #require(matchesFrame(settledEdge, smaller))

  let clamped = try #require(try await WindowManagement.resizeFocusedWindow(
    in: pid, change: .shrink, direction: .bottomTrailing, distance: 200, using: client,
  ))
  let requested = CGRect(
    origin: settledEdge.origin,
    size: CGSize(width: settledEdge.width - 200, height: settledEdge.height - 200),
  )
  let minimum = CGRect(origin: settledEdge.origin, size: CGSize(width: 200, height: 150))
  try await Task.sleep(for: .milliseconds(500))
  let settledMinimum = try #require(compositorFrame(windowID: windowID, pid: pid))
  print("Minimum Shrink: requested=\(clamped.requested) AX=\(clamped.observed) CG-settled=\(settledMinimum)")
  #expect(matchesFrame(clamped.requested, requested))
  #expect(matchesFrame(clamped.observed, minimum))
  #expect(matchesFrame(settledMinimum, minimum))
}

@MainActor
func verifyDisplayRoundTrip(
  pid: pid_t, windowID: CGWindowID, start: CGRect, size: CGSize, client: AccessibilitySystem.Client,
) async throws {
  let screens = NSScreen.screens
  guard screens.count == 2, let primary = screens.first else { return }

  func ax(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
  }
  let displays = screens.map { WindowManagement.Display(bounds: ax($0.frame), visibleBounds: ax($0.visibleFrame)) }
  let source = try #require(displays.firstIndex { $0.bounds == start })
  for destination in [displays[1 - source], displays[source]] {
    try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Keep the fixture frontmost.")
    let visible = destination.visibleBounds.intersection(destination.bounds)
    let expected = CGRect(
      x: visible.midX - size.width / 2,
      y: visible.midY - size.height / 2,
      width: size.width,
      height: size.height,
    )
    let result = try #require(try await WindowManagement.moveFocusedWindowToNextDisplay(
      in: pid,
      displays: displays,
      using: client,
    ))
    try await Task.sleep(for: .milliseconds(500))
    let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
    #expect(matchesFrame(result.requested, expected))
    try #require(matchesFrame(settled, expected))
    print("Next Display: CG-settled=\(settled) expected=\(expected)")
  }
  try await verifyRelativeTransfer(pid: pid, windowID: windowID, displays: displays, source: source, client: client)
}

@MainActor func verifyRelativeTransfer(
  pid: pid_t, windowID: CGWindowID, displays: [WindowManagement.Display], source: Int,
  client: AccessibilitySystem.Client,
) async throws {
  for (from, to) in [(source, 1 - source), (1 - source, source)] {
    try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Keep the fixture frontmost.")
    let sourceArea = displays[from].visibleBounds.intersection(displays[from].bounds)
    let destination = displays[to].visibleBounds.intersection(displays[to].bounds)
    let result: WindowManagement.FrameResult
    do {
      result = try #require(try await WindowManagement.moveFocusedWindowToNextDisplay(
        in: pid, displays: displays, mode: .relative, using: client,
      ))
    } catch {
      print(
        """
        Next Display relative failed: from=\(sourceArea) to=\(destination) \
        CG=\(String(describing: compositorFrame(windowID: windowID, pid: pid)))
        """,
      )
      throw error
    }
    let xScale = destination.width / sourceArea.width
    let yScale = destination.height / sourceArea.height
    let expected = CGRect(
      x: destination.minX + (result.original.minX - sourceArea.minX) * xScale,
      y: destination.minY + (result.original.minY - sourceArea.minY) * yScale,
      width: result.original.width * xScale,
      height: result.original.height * yScale,
    )
    try await Task.sleep(for: .milliseconds(500))
    let settled = try #require(compositorFrame(windowID: windowID, pid: pid))
    #expect(matchesFrame(result.requested, expected))
    try #require(matchesFrame(settled, expected))
    print("Next Display relative: CG-settled=\(settled) expected=\(expected)")
  }
}

func matchesFrame(_ actual: CGRect, _ expected: CGRect) -> Bool {
  zip(
    [actual.minX, actual.minY, actual.width, actual.height],
    [expected.minX, expected.minY, expected.width, expected.height],
  ).allSatisfy { abs($0 - $1) <= 1 }
}

/// The fixture supplies its actual window number; geometry is not used to identify it.
func compositorFrame(windowID: CGWindowID, pid: pid_t) -> CGRect? {
  guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
  else { return nil }

  let windows = rows.filter {
    ($0[kCGWindowNumber as String] as? CGWindowID) == windowID && ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
  }
  guard windows.count == 1, let bounds = windows[0][kCGWindowBounds as String] as? [String: Any] else { return nil }

  return CGRect(dictionaryRepresentation: bounds as CFDictionary)
}
