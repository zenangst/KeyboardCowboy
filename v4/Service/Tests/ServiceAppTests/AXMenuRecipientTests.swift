import AccessibilitySystem
import AppKit
import Testing

struct AXMenuRecipientTests {
  final class Child: Sendable {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    private let exited = DispatchSemaphore(value: 0)

    init(_ executable: URL) throws {
      process.executableURL = executable
      process.standardInput = input
      process.standardOutput = output
      process.terminationHandler = { [exited] _ in exited.signal() }
      try process.run()
    }

    func stop() {
      try? input.fileHandleForWriting.close()
      guard exited.wait(timeout: .now() + 5) == .success else {
        if process.isRunning { process.terminate() }
        Issue.record("AX fixture did not exit after input closed")
        return
      }

      #expect(process.terminationStatus == 0)
    }

    func send(_ command: String) throws -> UInt8 {
      try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
      return try #require(try output.fileHandleForReading.read(upToCount: 1)?.first)
    }
  }

  func compile(in directory: URL, sourceName: String = "AXMenuFixture.swift") throws -> URL {
    let executable = directory.appendingPathComponent("Fixture")
    let source = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(sourceName)
    let compiler = Process()
    compiler.executableURL = URL(filePath: "/usr/bin/swiftc")
    compiler.arguments = ["-parse-as-library", "-swift-version", "6", source.path, "-o", executable.path]
    try compiler.run()
    compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
    return executable
  }

  private func press(_ child: Child, owner: Int32, click: String, change: String? = nil) async throws -> Bool {
    let client = AccessibilitySystem.Client()
    let pid = child.process.processIdentifier
    let receipt = try await client.withApplication(processIdentifier: pid) { ax in
      try ax.read(.title, of: ax.application)
    }
    guard pid == owner, receipt.hasPrefix(click + ":"), child.process.isRunning else { return false }

    let before = try child.send("arm:" + receipt)
    defer { _ = try? child.send("disarm") }
    if change == "cancel" {
      withUnsafeCurrentTask { $0?.cancel() }
    } else if let change {
      _ = try child.send(change)
    }
    return try await client.withApplication(processIdentifier: pid) { ax in
      guard child.process.isRunning, try ax.processIdentifier(of: ax.application) == owner,
            try ax.read(.title, of: ax.application) == receipt else { return false }

      try ax.perform(.advertised(kAXPressAction), on: ax.application)
      return try child.send("count") == before + 1 && ax.read(.title, of: ax.application) == "dismissed"
    }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_AX_MENU_FIXTURE"] == "1"))
  func `disposable menu accepts only its own current right click`() async throws {
    try #require(AXIsProcessTrusted())
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = try compile(in: directory)
    let app = try Child(executable)
    defer { app.stop() }
    let other = try Child(executable)
    defer { other.stop() }
    let pid = app.process.processIdentifier
    let first = UUID().uuidString, second = UUID().uuidString
    #expect(try app.send(first) == 0)
    #expect(try other.send(first) == 0)
    #expect(try await !press(other, owner: pid, click: first))
    #expect(try app.send(second) == 0)
    #expect(try await !press(app, owner: pid, click: first))
    #expect(try await press(app, owner: pid, click: second))
    #expect(try app.send("count") == 1)
    #expect(try await !press(app, owner: pid, click: second))
    for change in ["unrelated", "dismiss", "replace", "disable"] {
      let token = UUID().uuidString
      #expect(try app.send(token) == 1)
      #expect(try await !press(app, owner: pid, click: token, change: change))
      #expect(try app.send("count") == 1)
    }
    let token = UUID().uuidString
    #expect(try app.send(token) == 1)
    let cancelled = Task { try await press(app, owner: pid, click: token, change: "cancel") }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try app.send("late") == 1)
    #expect(try app.send("count") == 1)
    #expect(try other.send("count") == 0)
  }
}
