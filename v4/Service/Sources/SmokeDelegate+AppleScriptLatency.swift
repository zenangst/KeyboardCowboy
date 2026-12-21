#if DEBUG || WINDOW_FOCUS_VALIDATION
  import AppKit
  import Carbon
  import Commands
  import MachPortSystem
  import ModifierRemappingFeature
  import ScriptingFeature
  import ServiceIPC
  import WorkflowRuntime

  extension ServiceDelegate {
    /// Control: no synthetic input, workflow dispatch, or helper launch.
    @concurrent static func measureStartupLatency() async throws {
      let start = ContinuousClock.now
      var longest = Duration.zero
      repeat {
        let queued = ContinuousClock.now
        let delivered = await MainActor.run { ContinuousClock.now }
        longest = max(longest, queued.duration(to: delivered))
        try await Task.sleep(for: .milliseconds(5))
      } while ContinuousClock.now < start + .seconds(1)
      print("Launch control, maximum main actor wait:", longest)
    }

    func measureScriptLatency(notificationCenter: Bool) async throws {
      guard let client = appleScriptClient else { throw ServiceIPC.Failure.unavailable }

      let runner = ServiceRunner(appleScriptClient: client, appleScriptConsent: { true }, openEditor: {})
      defer { runner.stop() }
      let input = LatencyInput()
      let runtime = input.makeRuntime()
      defer { runtime.stop() }
      var rule = ModifierRemapping.Document.WorkflowHold()
      rule.isEnabled = true
      runtime.applyWorkflowHold(rule)
      _ = try await input.sample("Launch", for: .seconds(1), startup: true)
      let idle = try await input.sample("Idle", for: .seconds(1))
      for label in ["Cold", "Warm"] {
        let start = ContinuousClock.now
        try await Self.runFixture("return 17", runner: runner)
        print(label, "ServiceRunner round trip:", start.duration(to: .now))
      }
      let before = client.submissionCount
      let counter = "set n to 0\nrepeat 300000000 times\nset n to n + 1\nend repeat\nreturn n"
      let task = Task {
        if notificationCenter {
          try await Self.runNotificationFixture(client, counter: counter)
        } else {
          try await Self.runFixture(counter, runner: runner)
        }
      }
      defer { task.cancel() }
      let deadline = ContinuousClock.now + .seconds(2)
      while client.pendingProcessID == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(2))
      }
      guard let pid = client.pendingProcessID, pid > 1, pid != getpid() else { throw ServiceIPC.Failure.unavailable }

      let loaded = try await input.sample("Loaded", for: .seconds(5))
      guard client.pendingProcessID == pid, kill(pid, 0) == 0, loaded - idle < .milliseconds(5)
      else { throw ServiceIPC.Failure.workflowFailed }

      task.cancel()
      do {
        try await task.value
        throw ServiceIPC.Failure.workflowFailed
      } catch ServiceIPC.Failure.runCancelled {
        guard client.submissionCount == before + 1 else { throw ServiceIPC.Failure.workflowFailed }

        print("Additional p95:", loaded - idle, "one submission, cancelled, no interruptions or lost edges")
      }
    }

    private static func runNotificationFixture(_ client: AppleScript.XPC, counter: String) async throws {
      // Substitute only the final UI effect; never toggle the user's Notification Center.
      let isolated = ScriptCommandDispatcher(.production, isolated: client)
      let dispatcher = ScriptCommandDispatcher(routes: .init(
        appleScriptInline: { source, id in
          guard id == "showNotificationCenter", source.contains("AXToggleUI") else {
            throw ServiceIPC.Failure.invalidRequest
          }

          print("Show Notification Center reached the isolated counter fixture")
          return try await isolated.executeReviewedAppleScript(id: id) { counter }
        },
        appleScriptFile: { _, _ in throw ServiceIPC.Failure.invalidRequest },
        jxaInline: { _ in throw ServiceIPC.Failure.invalidRequest },
        shellInline: { _ in throw ServiceIPC.Failure.invalidRequest },
        shellFile: { _ in throw ServiceIPC.Failure.invalidRequest },
        clearAppleScriptCache: {},
      ))
      let runner = ServiceRunner(
        appleScriptClient: client, appleScriptConsent: { true }, makeScriptDispatcher: { dispatcher }, openEditor: {},
      )
      defer { runner.stop() }
      let step = WorkflowRuntime.Step<ServiceRunner.Action>(
        metadata: .init(id: "center", name: "Center"), payload: .savedSystem(.showNotificationCenter),
      )
      _ = try await runner.execute([step], id: "center", lane: .serial)
    }

    private static func runFixture(_ source: String, runner: ServiceRunner) async throws {
      let script = Command.Script(
        kind: .appleScript(variant: .regular), source: .inline(source),
        meta: .init(id: "latency", name: "Latency"),
      )
      let step = WorkflowRuntime.Step<ServiceRunner.Action>(metadata: script.meta, payload: .appleScript(script))
      _ = try await runner.execute([step], id: "latency", lane: .serial)
    }
  }

  @MainActor private final class LatencyInput {
    private var tap: MachPortSystem.EventTap?
    private var tabHeld = false
    private var interruptions = 0
    private var output: [CGEvent] = []

    func makeRuntime() -> ModifierRemapRuntime {
      let keyboard = KeyboardActivation(makeRemapTap: { [self] signature, handler, disrupted in
        let memory = MachPortSystem.EventTap(inMemory: signature, handler: handler) { [self] reason in
          interruptions += 1
          disrupted(reason)
        }
        tap = memory
        return memory
      })
      let target = ModifierRemapRuntime.Target(pid: getpid(), launchDate: Date())
      let host = ModifierRemapRuntime.Host(
        hasAccess: { true }, secureInput: { false }, sessionActive: { true },
        keyHeld: { [self] in $0 == kVK_Tab && tabHeld },
        frontmost: { target }, notifications: NotificationCenter(),
        postSystem: { [self] event, _ in output.append(event) },
      )
      return ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    }

    private func chord() throws {
      guard let tap, tap.isEnabled, interruptions == 0 else { throw ServiceIPC.Failure.unavailable }

      func edge(_ code: Int, _ down: Bool) throws -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: down)
        else { throw ServiceIPC.Failure.unavailable }

        if code == kVK_Tab { tabHeld = down }
        event.flags = .maskNonCoalesced
        if code == kVK_Shift, down { event.flags.insert(.maskShift) }
        if code == kVK_Shift { event.type = .flagsChanged }
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
        return tap.deliverForValidation(event)
      }
      output.removeAll()
      guard try edge(kVK_Tab, true) == nil,
            try edge(kVK_ANSI_D, true)?.flags.contains(.maskSecondaryFn) == true,
            try edge(kVK_ANSI_D, false)?.flags.contains(.maskSecondaryFn) == true,
            let release = try edge(kVK_Tab, false), release.type == .flagsChanged,
            !release.flags.contains(.maskSecondaryFn), output.count == 1,
            output[0].type == .flagsChanged, output[0].flags.contains(.maskSecondaryFn),
            try edge(kVK_Shift, true)?.flags.contains(.maskShift) == true,
            try edge(kVK_Shift, false)?.flags.contains(.maskShift) == false
      else { throw ServiceIPC.Failure.workflowFailed }
    }

    /// Start timing off the main actor so a blocked Service cannot hide queueing delay.
    @concurrent func sample(_ label: String, for duration: Duration, startup: Bool = false) async throws -> Duration {
      let start = ContinuousClock.now
      var delays: [Duration] = []
      var longestWait = Duration.zero
      var longestChord = Duration.zero
      repeat {
        let queued = ContinuousClock.now
        let (entered, finished) = try await MainActor.run {
          let entered = ContinuousClock.now
          try chord()
          return (entered, ContinuousClock.now)
        }
        delays.append(queued.duration(to: .now))
        longestWait = max(longestWait, queued.duration(to: entered))
        longestChord = max(longestChord, entered.duration(to: finished))
        try await Task.sleep(for: .milliseconds(5))
      } while ContinuousClock.now < start + duration
      delays.sort()
      guard let maximum = delays.last else { throw ServiceIPC.Failure.workflowFailed }

      let p95 = delays[(delays.count - 1) * 95 / 100]
      print(label, start.duration(to: .now), "edges:", delays.count * 6,
            "p50:", delays[delays.count / 2], "p95:", p95, "max:", maximum)
      print(label, "maximum main actor wait:", longestWait, "maximum chord work:", longestChord)
      guard startup || (delays.count >= 100 && maximum < .milliseconds(50))
      else { throw ServiceIPC.Failure.workflowFailed }

      return p95
    }
  }
#endif
