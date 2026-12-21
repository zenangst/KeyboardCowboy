import Commands
import Foundation
@testable import ShortcutsFeature
import Testing
#if DEBUG
  import ProcessSystem
#endif

#if DEBUG
  private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ProcessSystem.Process.LaunchConfiguration] = []
    func record(_ value: ProcessSystem.Process.LaunchConfiguration) {
      lock.lock(); defer { lock.unlock() }
      storage.append(value)
    }

    var values: [ProcessSystem.Process.LaunchConfiguration] {
      lock.lock(); defer { lock.unlock() }
      return storage
    }
  }
#endif

private struct ShortcutFixture: Codable {
  let runShortcut: Command.Shortcut
}

private let identifiers = [
  "My Shortcut",
  "日本語 ✨",
  "  shortcut with spaces  ",
  "",
  "A7E8-1234",
  "--x; '$(echo hi)'\nnext",
]

private func savedFixture(identifier: String) -> [String: Any] {
  ["runShortcut": [
    "shortcutIdentifier": identifier,
    "meta": [
      "id": "saved-id",
      "name": "Display Name",
      "enabled": true,
      "delay": 1.5,
      "notification": "bezel",
      "variableName": "result",
    ],
  ]]
}

@Test(arguments: identifiers)
func `saved command round trips`(identifier: String) throws {
  let fixture = savedFixture(identifier: identifier)
  let data = try JSONSerialization.data(withJSONObject: fixture)
  let decoded = try JSONDecoder().decode(ShortcutFixture.self, from: data)
  let encoded = try JSONEncoder().encode(decoded)
  let actual = try #require(JSONSerialization.jsonObject(with: encoded) as? NSDictionary)
  #expect(actual == fixture as NSDictionary)
}

#if DEBUG
  @Test(arguments: identifiers)
  func `saved command reaches subprocess unchanged`(identifier: String) async throws {
    let data = try JSONSerialization.data(withJSONObject: savedFixture(identifier: identifier))
    let decoded = try JSONDecoder().decode(ShortcutFixture.self, from: data)
    let calls = Calls()
    let mock = ProcessSystem.Process.Mock(
      observeLaunch: { calls.record($0) },
      readStandardOutput: { Data("output".utf8) }, readStandardError: { nil },
    )
    try await ProcessSystem.Process.Testing.$mock.withValue(mock) { () async throws in
      #expect(try await Shortcuts.Executor.testing().run(
        decoded.runShortcut,
        cancellation: .checkBeforeLaunch,
      ) == "output")
    }
    #expect(calls.values.count == 1)
    #expect(calls.values.first?.executableURL?.path == "/usr/bin/shortcuts")
    #expect(calls.values.first?.arguments == ["run", identifier])
    #expect(calls.values.first?.environment == nil)
    #expect(calls.values.first?.currentDirectoryURL == nil)
  }

  @Test(arguments: [
    (Data("hello".utf8) as Data?, "hello" as String?),
    (Data("hello\n\n".utf8), "hello\n\n"),
    (Data(), ""),
    (nil, nil),
    (Data([0xFF]), nil),
  ])
  func `successful output`(stdout: Data?, expected: String?) async throws {
    let mock = ProcessSystem.Process.Mock(readStandardOutput: { stdout }, readStandardError: { Data("ignored".utf8) })
    try await ProcessSystem.Process.Testing.$mock.withValue(mock) { () async throws in
      #expect(try await Shortcuts.Executor.testing().run("name", cancellation: .ignore) == expected)
    }
  }

  @Test(arguments: [(nil as Data?, "" as String?), (Data([0xFF]), nil), (Data("🧪\n".utf8), "🧪\n")])
  func `captured stdout distinguishes empty from invalid UTF 8`(stdout: Data?, expected: String?) async throws {
    let mock = ProcessSystem.Process.Mock(readStandardOutput: { stdout })
    try await ProcessSystem.Process.Testing.$mock.withValue(mock) { () async throws in
      #expect(try await Shortcuts.Executor.testing().runCapturingStdout("name", cancellation: .ignore) == expected)
    }
  }

  @Test(arguments: [(Data("error\n".utf8) as Data?, "error\n"), (Data(), ""), (nil, ""), (Data([0xFF]), "")])
  func `failed output`(stderr: Data?, expected: String) async {
    let mock = ProcessSystem.Process.Mock(
      terminationStatus: 42,
      readStandardOutput: { Data("ignored".utf8) },
      readStandardError: { stderr },
    )
    await ProcessSystem.Process.Testing.$mock.withValue(mock) {
      await #expect(throws: Shortcuts.ExecutionError.executionFailed(expected)) {
        try await Shortcuts.Executor.testing().run("name", cancellation: .ignore)
      }
    }
  }

  private enum SubprocessFailure: Error, Equatable { case launch, stdout, stderr }

  private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func record(_ event: String) { lock.lock(); defer { lock.unlock() }; storage.append(event) }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return storage }
  }

  @Test(arguments: [SubprocessFailure.launch, .stdout, .stderr])
  private func `subprocess errors propagate`(error: SubprocessFailure) async {
    let events = Events()
    let mock = ProcessSystem.Process.Mock(
      run: { events.record("launch"); if error == .launch { throw error } },
      waitUntilExit: {
        events.record("wait")
      }, observeTerminationStatus: { events.record("status") }, readStandardOutput: {
        events.record("stdout")
        if error == .stdout { throw error }; return Data()
      }, readStandardError: {
        events.record("stderr")
        if error == .stderr { throw error }; return Data()
      },
    )
    await ProcessSystem.Process.Testing.$mock.withValue(mock) {
      await #expect(throws: error) { try await Shortcuts.Executor.testing().run("name", cancellation: .ignore) }
    }
    switch error {
    case .launch: #expect(events.values == ["launch"])
    case .stdout: #expect(events.values == ["launch", "stdout", "wait"])
    case .stderr: #expect(events.values == ["launch", "stdout", "stderr", "wait"])
    }
  }

  @Test(arguments: [Int32(0), 42])
  func `status is read after wait`(status: Int32) async {
    let events = Events()
    let mock = ProcessSystem.Process.Mock(
      run: { events.record("launch") },
      waitUntilExit: { events.record("wait") },
      terminationStatus: status,
      observeTerminationStatus: { events.record("status") },
      readStandardOutput: { events.record("stdout"); return Data("out".utf8) },
      readStandardError: { events.record("stderr"); return Data("err".utf8) },
    )
    await ProcessSystem.Process.Testing.$mock.withValue(mock) {
      if status == 0 {
        #expect(await (try? Shortcuts.Executor.testing().run("name", cancellation: .ignore)) == "out")
      } else {
        await #expect(throws: Shortcuts.ExecutionError.executionFailed("err")) {
          try await Shortcuts.Executor.testing().run("name", cancellation: .ignore)
        }
      }
    }
    #expect(events.values == ["launch", "stdout", "stderr", "wait", "status"])
  }

  @Test func `cancellation at subprocess boundary`() async throws {
    let calls = Calls()
    let mock = ProcessSystem.Process.Mock(
      observeLaunch: { calls.record($0) },
      readStandardOutput: { Data("ran".utf8) },
      readStandardError: { nil },
    )
    try await ProcessSystem.Process.Testing.$mock.withValue(mock) {
      let task = Task { () throws in
        withUnsafeCurrentTask { $0?.cancel() }
        await #expect(throws: CancellationError.self) {
          try await Shortcuts.Executor.testing().run("blocked", cancellation: .checkBeforeLaunch)
        }
        #expect(calls.values.isEmpty)
        #expect(try await Shortcuts.Executor.testing().run("allowed", cancellation: .ignore) == "ran")
      }
      try await task.value
    }
    #expect(calls.values.count == 1)
    #expect(calls.values.first?.arguments == ["run", "allowed"])
  }

  private actor SuspendedExecution {
    private var started: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private var didStart = false

    func run() async -> String {
      didStart = true
      started?.resume()
      started = nil
      await withCheckedContinuation { release = $0 }
      return "finished"
    }

    func waitUntilStarted() async {
      if didStart { return }
      await withCheckedContinuation { started = $0 }
    }

    func finish() {
      release?.resume()
      release = nil
    }
  }

  @Test(arguments: [Shortcuts.CancellationPolicy.checkBeforeLaunch, .ignore])
  func `cancellation after launch does not replace result`(policy: Shortcuts.CancellationPolicy) async throws {
    let execution = SuspendedExecution()
    let executor = Shortcuts.Executor(execute: { _ in await execution.run() })
    let task = Task { try await executor.run("name", cancellation: policy) }
    await execution.waitUntilStarted()
    task.cancel()
    await execution.finish()
    #expect(try await task.value == "finished")
  }
#endif
