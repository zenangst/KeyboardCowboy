#if DEBUG || WINDOW_FOCUS_VALIDATION
  import Commands
  import Foundation
  import OSAKit
  import ScriptingFeature
  import ServiceIPC
  import WorkflowRuntime

  /// Deliberately bypass client validation to exercise the signed helper's wire checks.
  @objc private protocol TransportFixture {
    func execute(
      _ data: Data, kind: Int, id: UUID, deadline: UInt64, reply: @escaping @Sendable (Bool, String?) -> Void,
    )
  }

  extension ServiceDelegate {
    func verifyAppleScriptTransport() async throws {
      guard let appleScriptClient else { throw ServiceIPC.Failure.unavailable }

      let probe = TransportProbe(client: appleScriptClient)
      try await probe.files()
      try await probe.results()
      try await probe.rejectMalformedRequests()
      try await probe.workflowFailures()
      try await probe.check(.inline("return 73"), output: "73")
      print("Transport recovered; one submission per admitted request, no retries")
    }
  }

  @MainActor private struct TransportProbe {
    let client: AppleScript.XPC
    let dispatcher: ScriptCommandDispatcher
    let limit = AppleScript.FileSourceSnapshot.maximumByteCount
    let makeText = "set s to \"é\"\nrepeat 19 times\nset s to s & s\nend repeat\nreturn s"

    init(client: AppleScript.XPC) {
      self.client = client
      dispatcher = ScriptCommandDispatcher(.production, isolated: client)
    }

    func check(_ source: ScriptRequest.Source, output: String?, failure: AppleScript.XPC.Failure? = nil) async throws {
      let before = client.submissionCount
      let request = ScriptRequest(id: "transport", kind: .appleScript(.regular), source: source)
      do {
        let value = try await dispatcher.execute(request)
        guard failure == nil, value == output else { throw ServiceIPC.Failure.invalidResponse }
      } catch let error as AppleScript.XPC.Failure where error == failure {}
      let expected = failure == .invalidPayload ? 0 : 1
      guard client.submissionCount == before + expected else { throw ServiceIPC.Failure.invalidResponse }
    }

    func files() async throws {
      let manager = FileManager.default
      let directory = manager.temporaryDirectory.appending(path: UUID().uuidString)
      try manager.createDirectory(at: directory, withIntermediateDirectories: false)
      defer { try? manager.removeItem(at: directory) }
      let source = directory.appending(path: "ordinary script.applescript")
      let compiled = directory.appending(path: "ordinary script.scpt")
      for number in [17, 23] {
        let text = "return \(number)"
        try Data(text.utf8).write(to: source, options: .atomic)
        try await check(.path(source.path), output: String(number))
        guard let bytes = OSAScript(source: text).compiledData(forType: OSAStorageScriptType, using: [], error: nil)
        else { throw ServiceIPC.Failure.invalidRequest }

        try bytes.write(to: compiled, options: .atomic)
        try await check(.path(compiled.path), output: String(number))
      }
      try manager.removeItem(at: compiled)
      try await check(.path(compiled.path), output: nil, failure: .executionFailed)
      print("Ordinary source and compiled files: replacement observed, missing file rejected")
    }

    func results() async throws {
      try await check(.inline("return"), output: nil)
      try await check(.inline("return \"\""), output: "")
      try await check(.inline(""), output: nil, failure: .invalidPayload)
      try await check(.inline("return 17\0"), output: nil, failure: .invalidPayload)
      try await check(.inline("set x to"), output: nil, failure: .executionFailed)
      try await check(.inline("error number -2700"), output: nil, failure: .executionFailed)
      print("Nil and empty preserved; compile and runtime errors propagated")
      let prefix = "return 7 --"
      let request = prefix + String(repeating: "a", count: limit - prefix.utf8.count)
      try await check(.inline(request), output: "7")
      try await check(.inline(request + "a"), output: nil, failure: .invalidPayload)
      try await check(.inline(makeText), output: String(repeating: "é", count: limit / 2))
      try await check(.inline(makeText + " & \"a\""), output: nil, failure: .executionFailed)
      print("Requests and UTF-8 replies: 1 MiB accepted, one extra byte rejected without truncation")
    }

    func workflowFailures() async throws {
      let runner = ServiceRunner(appleScriptClient: client, appleScriptConsent: { true }, openEditor: {})
      defer { runner.stop() }
      for source in ["set x to", "error number -2700", makeText + " & \"a\""] {
        let before = client.submissionCount
        let steps = [source, "return 73"].enumerated().map { index, text in
          let script = Command.Script(
            kind: .appleScript(variant: .regular), source: .inline(text),
            meta: .init(id: "step-\(index)", name: "Fixture"),
          )
          return WorkflowRuntime.Step<ServiceRunner.Action>(metadata: script.meta, payload: .appleScript(script))
        }
        do {
          _ = try await runner.execute(steps, id: "transport", lane: .serial)
          throw ServiceIPC.Failure.invalidResponse
        } catch ServiceIPC.Failure.workflowFailed {
          guard client.submissionCount == before + 1 else { throw ServiceIPC.Failure.invalidResponse }
        }
      }
      print("Service: compile error, runtime error and oversized reply each stopped before the second step")
    }

    func rejectMalformedRequests() async throws {
      guard let host = Bundle.main.bundleIdentifier,
            let team = Bundle.main.object(forInfoDictionaryKey: "SigningTeam") as? String
      else { throw ServiceIPC.Failure.unavailable }

      let identifier = host + ".AppleScriptExecutor"
      let connection = NSXPCConnection(serviceName: identifier)
      connection.setCodeSigningRequirement(
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\"",
      )
      connection.remoteObjectInterface = NSXPCInterface(with: TransportFixture.self)
      connection.resume()
      defer { connection.invalidate() }
      let valid = Data("return 7".utf8)
      let invalid = [
        (99, valid), (0, Data([0xFF])), (0, Data()), (0, valid + Data([0])),
        (1, valid), (1, Data("FasdUAS truncated".utf8)), (2, Data()), (2, Data([97, 0, 98])),
        (2, Data([0xFF])), (0, valid + Data(repeating: 32, count: limit + 1 - valid.count)),
      ]
      for (kind, bytes) in invalid {
        let rejected: Bool = try await withCheckedThrowingContinuation { continuation in
          let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in
            continuation.resume(throwing: ServiceIPC.Failure.transportError)
          }
          guard let endpoint = proxy as? TransportFixture else {
            continuation.resume(throwing: ServiceIPC.Failure.invalidRequest)
            return
          }

          let deadline = (DispatchTime.now() + 10).uptimeNanoseconds
          endpoint.execute(bytes, kind: kind, id: UUID(), deadline: deadline) { success, output in
            continuation.resume(returning: !success && output == nil)
          }
        }
        guard rejected else {
          print("Unexpected acceptance: kind", kind, "byte count", bytes.count)
          throw ServiceIPC.Failure.invalidResponse
        }
      }
      print("Helper rejected", invalid.count, "malformed or oversized wire requests without output")
    }
  }
#endif
