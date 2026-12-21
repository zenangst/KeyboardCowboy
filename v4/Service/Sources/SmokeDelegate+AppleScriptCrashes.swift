#if DEBUG || WINDOW_FOCUS_VALIDATION
  import Commands
  import Darwin
  import Foundation
  import ScriptingFeature
  import ServiceIPC
  import WorkflowRuntime

  extension ServiceDelegate {
    static func verifyAppleScriptCrashes() async throws {
      let domain = "AppleScriptCrashes.\(UUID())"
      let service = try disposableService(domain: domain)
      defer {
        service.runner.stop()
        UserDefaults.standard.removePersistentDomain(forName: domain)
      }
      let client = try await service.warmClient()
      try await service.crashBeforeSubmission(client)
      try await service.crashAfterSubmission(client)
    }

    private func crashBeforeSubmission(_ client: AppleScript.XPC) async throws {
      let before = client.submissionCount
      let pid = client.peerProcessID
      var barriers = 0
      let probe = ServiceRunner(
        appleScriptClient: client, appleScriptConsent: { [preferences] in preferences.appleScriptHostApproved },
        runSavedSystemAction: { _ in
          barriers += 1
          guard barriers == 1, client.pendingProcessID == nil else { throw ServiceIPC.Failure.invalidResponse }

          try await Self.terminateValidationPeer(client, pid: pid)
          guard client.submissionCount == before, client.completionCount == before
          else { throw ServiceIPC.Failure.invalidResponse }

          print("Before submission: idle helper interrupted, zero requests or replies")
          return .invoked
        }, openEditor: {},
      )
      defer { probe.stop() }
      let script = Command.Script(
        kind: .appleScript(variant: .regular), source: .inline("return 17"), meta: .init(id: "fresh", name: "Fresh"),
      )
      let steps: [WorkflowRuntime.Step<ServiceRunner.Action>] = [
        .init(metadata: .init(id: "barrier", name: "Barrier"), payload: .savedSystem(.showDesktop)),
        .init(metadata: script.meta, payload: .appleScript(script)),
      ]
      let start = ContinuousClock.now
      let result = try await probe.execute(steps, id: "before", lane: .serial)
      guard result.outcome == .succeeded, barriers == 1, client.peerProcessID > 1, client.peerProcessID != pid,
            client.submissionCount == before + 1, client.completionCount == before + 1, client.pendingProcessID == nil
      else { throw ServiceIPC.Failure.invalidResponse }

      print("Before: success, one submission and completion:", pid, "→", client.peerProcessID, start.duration(to: .now))
    }

    private func crashAfterSubmission(_ client: AppleScript.XPC) async throws {
      let before = client.submissionCount
      let pid = client.peerProcessID
      let workflow = Task { try await self.runStalledFixture() }
      defer { workflow.cancel() }
      let deadline = ContinuousClock.now + .seconds(2)
      while client.pendingProcessID == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      try await Task.sleep(for: .milliseconds(250))
      guard client.pendingProcessID == pid, client.submissionCount == before + 1
      else { throw ServiceIPC.Failure.invalidResponse }

      try await Self.terminateValidationPeer(client, pid: pid)
      do {
        try await workflow.value
        throw ServiceIPC.Failure.invalidResponse
      } catch ServiceIPC.Failure.workflowOutcomeUnknown {
        print("After submission: workflowOutcomeUnknown")
      }
      let expected = before + 1
      guard client.pendingProcessID == nil, client.submissionCount == expected, client.completionCount == expected
      else { throw ServiceIPC.Failure.invalidResponse }

      print("Crash: submissions", expected - before, "completions", client.completionCount - before, "no tail or retry")
      let start = ContinuousClock.now
      _ = try await warmClient()
      guard client.peerProcessID > 1, client.peerProcessID != pid, client.submissionCount == expected + 1,
            client.completionCount == expected + 1, client.pendingProcessID == nil
      else { throw ServiceIPC.Failure.invalidResponse }

      print("Fresh request returned 17 once:", pid, "→", client.peerProcessID, "in", start.duration(to: .now))
    }

    private static func terminateValidationPeer(_ client: AppleScript.XPC, pid: pid_t) async throws {
      // Never target a process by name or a caller-supplied PID.
      let expected = Bundle.main.bundleURL.appending(
        path: "Contents/XPCServices/AppleScriptExecutor.xpc/Contents/MacOS/AppleScriptExecutor",
      )
      let interruptions = client.interruptionCount
      var path = [UInt8](repeating: 0, count: 4096)
      guard pid > 1, pid != getpid(), proc_pidpath(pid, &path, UInt32(path.count)) > 0,
            let actual = String(bytes: path.prefix { $0 != 0 }, encoding: .utf8),
            URL(filePath: actual).resolvingSymlinksInPath() == expected.resolvingSymlinksInPath(),
            client.peerProcessID == pid, kill(pid, SIGKILL) == 0 else { throw ServiceIPC.Failure.unavailable }

      let deadline = ContinuousClock.now + .seconds(2)
      while client.interruptionCount == interruptions, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      guard client.interruptionCount == interruptions + 1 else { throw ServiceIPC.Failure.invalidResponse }
    }
  }
#endif
