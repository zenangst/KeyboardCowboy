import AccessibilitySystem
import AppKit
@testable import ServiceApp
import Testing

extension AXMenuRecipientTests {
  @MainActor
  @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_AX_FOREGROUND_FIXTURE"] == "1"))
  func `foreground AppKit window requires a distinct owned AX recipient`() async throws {
    try #require(AXIsProcessTrusted())
    let session = try #require(CGSessionCopyCurrentDictionary() as? [String: Any])
    try #require(session["CGSSessionScreenIsLocked"] as? Bool != true, "Unlock the test session first")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let contents = directory.appendingPathComponent("Fixture.app/Contents")
    let binaries = contents.appendingPathComponent("MacOS")
    try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": "test.axfixture.\(UUID().uuidString)",
                "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL", "CFBundleName": "AX Fixture"]
    try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
    let child = try Child(compile(in: binaries, sourceName: "AXStandardFixture.swift"))
    defer { child.stop() }
    let id = try verifiedWindow(of: child)
    let pid = child.process.processIdentifier
    let target = WindowFocusTarget(id: id, pid: pid, launchDate: nil)
    let client = AccessibilitySystem.Client()
    let before = try await client.withApplication(processIdentifier: pid) { ax in
      try checkWindow(in: ax, id: id, pid: pid) == ax.application
    }
    try #require(try child.send("activate") == 0)
    func active() throws -> Bool {
      try child.send("active") == 1 && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
        target.exists(onScreenOnly: true)
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while try !active(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(try active())
    let after = try await client.withApplication(processIdentifier: pid) { ax in
      let window = try checkWindow(in: ax, id: id, pid: pid)
      if window == ax.application {
        #expect(throws: AccessibilitySystem.Failure.self) { try ax.focusedWindow() }
        return true
      }
      try #require(try ax.focusedWindow() == window)
      try #require(try ax.windowIDCandidate(for: window, matching: id) == id)
      return false
    }
    try #require(try active())
    print("Foreground CG \(id), PID \(pid), alias before \(before), alias after \(after)")
    #expect(try child.send("count") == 0)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_AX_MENU_FIXTURE"] == "1"))
  func `standard AppKit windows and menus never substitute the application or a stale item`() async throws {
    try #require(AXIsProcessTrusted())
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = try compile(in: directory, sourceName: "AXStandardFixture.swift")
    let child = try Child(executable)
    defer { child.stop() }
    let peer = try Child(executable)
    defer { peer.stop() }
    let id = try verifiedWindow(of: child)
    let peerID = try verifiedWindow(of: peer)
    let pid = child.process.processIdentifier
    try #require(id != peerID && !owns(peerID, pid: pid))
    let client = AccessibilitySystem.Client()
    let peerPID = peer.process.processIdentifier
    try await client.withApplication(processIdentifier: peerPID) { ax in
      _ = try checkWindow(in: ax, id: peerID, pid: peerPID)
    }
    let recovered = try await checkVisibility(child, id: id, peerID: peerID, client: client)
    try await client.withApplication(processIdentifier: pid) { ax in
      let window = try checkWindow(in: ax, id: id, pid: pid)
      try #require(recovered == (window != ax.application))
      let bar = try #require(try ax.menuBar())
      try #require(try ax.read(.role, of: bar).rawValue == kAXMenuBarRole)
      let entries = try ax.children(of: bar).filter { try ax.read(.title, of: $0) == "Fixture Actions" }
      let entry = try #require(entries.first)
      try #require(entries.count == 1)
      try #require(try ax.parent(of: entry) == bar && ax.processIdentifier(of: entry) == pid)
      let original = try #require(try menu(in: ax, under: entry, pid: pid))
      #expect(Set([ax.application, bar, entry, original.menu, original.item]).count == 5)
      #expect(original.menu != window)
      #expect(try child.send("replace") == 0)
      let replacement = try #require(try menu(in: ax, under: entry, pid: pid))
      #expect(original.menu != replacement.menu && original.item != replacement.item)
      #expect(try !press(original, in: ax, under: entry, pid: pid))
      #expect(try child.send("dismiss") == 0)
      #expect(try !press(replacement, in: ax, under: entry, pid: pid))
      #expect(try child.send("replace") == 0)
      let current = try #require(try menu(in: ax, under: entry, pid: pid))
      #expect(try press(current, in: ax, under: entry, pid: pid))
      #expect(try !press(current, in: ax, under: entry, pid: pid))
      #expect(try child.send("count") == 1)
      #expect(try peer.send("count") == 0)
    }
  }

  private func checkVisibility(
    _ child: Child, id: CGWindowID, peerID: CGWindowID, client: AccessibilitySystem.Client,
  ) async throws -> Bool {
    let pid = child.process.processIdentifier
    let target = WindowFocusTarget(id: id, pid: pid, launchDate: nil)
    func confirmVisibility(_ visible: Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(1)
      while target.exists(onScreenOnly: true) != visible, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(child.process.isRunning && owns(id, pid: pid) && target.exists(onScreenOnly: true) == visible)
    }
    try #require(try child.send("hide") == 0)
    try await confirmVisibility(false)
    let hidden = try await client.withApplication(processIdentifier: pid) { ax in
      try ax.windows().count
    }
    try #require(try child.send("show") == 0)
    try await confirmVisibility(true)
    let recovered = try await client.withApplication(processIdentifier: pid) { ax in
      var reads = 0
      let found = try WindowFocusTarget.readCandidates { incomplete in
        reads += 1
        try #require(child.process.isRunning && target.exists(onScreenOnly: true))
        let windows = try ax.windows()
        let ids = try ax.windowIDCandidates(for: windows)
        try #require(!ids.contains(peerID))
        let matches = zip(windows, ids).filter { $0.1 == id }
        incomplete = matches.isEmpty
        guard matches.count == 1, let window = matches.first?.0 else { return false }

        try #require(window != ax.application && windows.count == 1)
        try #require(try ax.read(.role, of: window) == .window && ax.processIdentifier(of: window) == pid)
        return try ax.windowIDCandidate(for: window, matching: id) == id && target.exists(onScreenOnly: true)
      }
      #expect(found || reads == 2)
      print("Deferred AX: hidden \(hidden), visible CG \(id), PID \(pid), reads \(reads), recovered \(found)")
      return found
    }
    try #require(try child.send("count") == 0)
    return recovered
  }

  private func checkWindow(
    in ax: AccessibilitySystem.Session, id: CGWindowID, pid: pid_t,
  ) throws -> AccessibilitySystem.Element {
    let alias = try rawWindowAliasesApplication(pid)
    let windows = try ax.windows()
    let window = try #require(windows.first)
    try #require(windows.count == 1 && (window == ax.application) == alias)
    let candidate = try ax.windowIDCandidate(for: window)
    try #require(try ax.processIdentifier(of: window) == pid)
    print("AppKit/CG window: \(id), owner: \(pid), AX candidate: \(String(describing: candidate))")
    if alias {
      #expect(candidate == nil)
      #expect(throws: AccessibilitySystem.Failure.self) { try ax.windowIdentity(window) }
    } else {
      #expect(candidate == id)
      #expect(try ax.read(.role, of: window) == .window)
      let identity = try ax.windowIdentity(window)
      #expect(try ax.matchesWindow(identity, window))
    }
    return window
  }

  private func verifiedWindow(of child: Child) throws -> CGWindowID {
    let size = MemoryLayout<CGWindowID>.size
    let bytes = try #require(try child.output.fileHandleForReading.read(upToCount: size))
    try #require(bytes.count == size)
    let id = bytes.withUnsafeBytes { $0.loadUnaligned(as: CGWindowID.self) }
    try #require(try child.send("ready") == 0)
    try #require(id != kCGNullWindowID && owns(id, pid: child.process.processIdentifier))
    return id
  }

  private func owns(_ id: CGWindowID, pid: pid_t) -> Bool {
    // A fully transparent window may be absent from .optionIncludingWindow.
    let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
    return rows?.contains {
      $0[kCGWindowNumber as String] as? CGWindowID == id && $0[kCGWindowOwnerPID as String] as? pid_t == pid
    } == true
  }

  private func rawWindowAliasesApplication(_ pid: Int32) throws -> Bool {
    let app = AXUIElementCreateApplication(pid)
    var value: CFTypeRef?
    try #require(AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success)
    let windows = try #require(value as? [AXUIElement])
    try #require(windows.count == 1)
    let window = windows[0]
    let alias = CFEqual(window, app)
    try #require(AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &value) == .success)
    let role = try #require(value as? String)
    #expect(role == (alias ? kAXApplicationRole : kAXWindowRole))
    print("Raw AXWindows role: \(role), equal to application: \(alias)")
    return alias
  }

  private typealias Target = (menu: AccessibilitySystem.Element, item: AccessibilitySystem.Element)

  private func press(
    _ expected: Target, in ax: AccessibilitySystem.Session, under entry: AccessibilitySystem.Element, pid: Int32,
  ) throws -> Bool {
    guard let current = try menu(in: ax, under: entry, pid: pid), current == expected else { return false }

    try ax.perform(.advertised(kAXPressAction), on: current.item)
    return true
  }

  private func menu(
    in ax: AccessibilitySystem.Session, under entry: AccessibilitySystem.Element, pid: Int32,
  ) throws -> Target? {
    let menus = try ax.children(of: entry)
    guard menus.count == 1, let menu = menus.first else { return nil }

    let items = try ax.children(of: menu)
    guard items.count == 1, let item = items.first else { return nil }

    try #require(try ax.read(.role, of: menu).rawValue == kAXMenuRole)
    try #require(try ax.read(.role, of: item).rawValue == kAXMenuItemRole)
    try #require(try ax.processIdentifier(of: menu) == pid && ax.processIdentifier(of: item) == pid)
    try #require(try ax.parent(of: menu) == entry && ax.parent(of: item) == menu)
    try #require(try ax.read(.title, of: item) == "Enter" && ax.read(.enabled, of: item))
    return (menu, item)
  }
}
