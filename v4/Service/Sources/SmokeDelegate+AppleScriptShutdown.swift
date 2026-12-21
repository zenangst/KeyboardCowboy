#if DEBUG || WINDOW_FOCUS_VALIDATION
  import AppKit
  import Commands
  import Configuration
  import ScriptingFeature
  import ServiceIPC
  import WorkflowRuntime

  extension ServiceDelegate {
    static func disposableService(domain: String) throws -> ServiceDelegate {
      guard let defaults = UserDefaults(suiteName: domain) else { throw ServiceIPC.Failure.unavailable }

      let preferences = ServicePreferences(defaults: defaults, domain: domain)
      preferences.setAppleScriptHostApproved(true)
      let keyboard = KeyboardActivation()
      return ServiceDelegate(
        preferences: preferences, keyboard: keyboard, modifierRemaps: ModifierRemapRuntime(keyboard: keyboard),
      )
    }

    func warmClient() async throws -> AppleScript.XPC {
      guard let client = appleScriptClient else { throw ServiceIPC.Failure.unavailable }

      // Establish the signed peer identity before checking its PID during a pending request.
      let dispatcher = ScriptCommandDispatcher(.production, isolated: client)
      let warm = try await dispatcher.executeReviewedAppleScript(id: "warm") { "return 17" }
      guard warm == "17" else { throw ServiceIPC.Failure.workflowFailed }

      return client
    }

    static func verifyAppleScriptShutdown() async throws {
      let domain = "AppleScriptShutdown.\(UUID())"
      let service = try disposableService(domain: domain)
      UserDefaults.standard.removePersistentDomain(forName: domain)
      let client = try await service.warmClient()
      let before = client.submissionCount
      let task = Task { try await service.runStalledFixture() }
      let deadline = ContinuousClock.now + .seconds(2)
      while client.pendingProcessID == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      guard let pid = client.pendingProcessID, pid > 1, pid != getpid(), kill(pid, 0) == 0
      else { throw ServiceIPC.Failure.workflowFailed }

      FileHandle.standardOutput.write(Data("Stalled executor PID: \(pid)\n".utf8))
      try await Task.sleep(for: .milliseconds(250))
      guard client.pendingProcessID == pid else { throw ServiceIPC.Failure.workflowFailed }

      try await service.verifyQuit(pid: pid)
      do {
        try await task.value
        throw ServiceIPC.Failure.workflowFailed
      } catch ServiceIPC.Failure.runCancelled {
        print("Stalled workflow cancelled")
      }
      do {
        let dispatcher = ScriptCommandDispatcher(.production, isolated: client)
        _ = try await dispatcher.executeReviewedAppleScript(id: "after-stop") { "return 19" }
        throw ServiceIPC.Failure.workflowFailed
      } catch is CancellationError {
        guard client.submissionCount == before + 1 else { throw ServiceIPC.Failure.workflowFailed }

        print("One stalled submission, no tail or retry, post-stop dispatch rejected")
      }
    }

    static func verifyAppleScriptHandoff() async throws {
      let domain = "AppleScriptHandoff.\(UUID())"
      let service = try disposableService(domain: domain)
      defer {
        service.runner.stop()
        UserDefaults.standard.removePersistentDomain(forName: domain)
      }
      let client = try await service.warmClient()

      let document = try ConfigurationReader.parse(Data(#"[{"id":"c","name":"Fixture","groups":[]}]"#.utf8))
      let replacement = try ConfigurationReader.parse(document.source + Data(" ".utf8))
      service.runner.loadConfiguration(document)
      for revoke in [false, true] {
        let before = client.submissionCount
        let task = Task { try await service.runStalledFixture(iterations: 5_000_000) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while client.pendingProcessID == nil, ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(100))
        guard let pid = client.pendingProcessID, pid > 1, pid != getpid(), kill(pid, 0) == 0
        else { throw ServiceIPC.Failure.workflowFailed }

        if revoke { service.setAppleScriptHostApproved(false) }
        service.runner.loadConfiguration(replacement)
        service.runner.loadConfiguration(document)
        if revoke { service.setAppleScriptHostApproved(true) }
        do {
          try await task.value
          throw ServiceIPC.Failure.invalidResponse
        } catch let failure as ServiceIPC.Failure {
          guard failure == (revoke ? .runCancelled : .staleConfiguration),
                client.submissionCount == before + 1, client.pendingProcessID == nil,
                service.runner.appleScriptAllowed() else { throw ServiceIPC.Failure.invalidResponse }

          print("Reload and restore, revoke/re-enable:", revoke, failure.rawValue, "one submission, no tail or retry")
        }
      }
    }

    func runStalledFixture(iterations: Int = 300_000_000) async throws {
      guard let session = runner.workflowSession else { throw ServiceIPC.Failure.unavailable }

      let script = Command.Script(
        kind: .appleScript(variant: .regular),
        source: .inline("set n to 0\nrepeat \(iterations) times\nset n to n + 1\nend repeat\nreturn n"),
        meta: .init(id: "stall", name: "Stall"),
      )
      let steps: [WorkflowRuntime.Step<ServiceRunner.Action>] = [
        .init(metadata: script.meta, payload: .appleScript(script)),
        .init(metadata: .init(id: "tail", name: "Tail"), payload: .appleScript(script)),
      ]
      let saved = ServiceRunner.SavedRun(session: session, revision: runner.configurationRevision)
      _ = try await runner.execute(steps, id: "stall", lane: .serial, savedRun: saved)
    }

    private func verifyQuit(pid: pid_t) async throws {
      let start = ContinuousClock.now
      var replies = 0
      guard prepareToQuit(reply: { replies += 1 }) == .terminateLater,
            prepareToQuit(reply: { replies += 1 }) == .terminateLater else { throw ServiceIPC.Failure.workflowFailed }

      while replies == 0, ContinuousClock.now < start + .seconds(1) {
        try await Task.sleep(for: .milliseconds(5))
      }
      let elapsed = start.duration(to: .now)
      guard elapsed < .seconds(1), replies == 1, prepareToQuit(reply: { replies += 1 }) == .terminateNow
      else { throw ServiceIPC.Failure.workflowFailed }

      while kill(pid, 0) == 0, ContinuousClock.now < start + .seconds(2) {
        try await Task.sleep(for: .milliseconds(10))
      }
      guard kill(pid, 0) == -1, errno == ESRCH, replies == 1 else { throw ServiceIPC.Failure.workflowFailed }

      print("Quit barrier released once after", elapsed, "helper exited:", pid)
    }
  }
#endif
