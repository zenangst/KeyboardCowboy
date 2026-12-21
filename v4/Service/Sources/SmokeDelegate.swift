#if DEBUG || WINDOW_FOCUS_VALIDATION
  import AppKit
  import Commands
  import HostInput
  import ServiceIPC
  import WorkflowRuntime
  #if DEBUG
    import HostOpen
  #endif

  extension ServiceDelegate {
    func runSmokeIfRequested(_ arguments: [String]) -> Bool {
      let scriptChecks: [String: @MainActor () async throws -> Void] = [
        "--smoke-startup-latency": { try await Self.measureStartupLatency() },
        "--smoke-applescript-isolation": verifyAppleScriptHost,
        "--smoke-applescript-shutdown": Self.verifyAppleScriptShutdown,
        "--smoke-applescript-handoff": Self.verifyAppleScriptHandoff,
        "--smoke-applescript-crashes": Self.verifyAppleScriptCrashes,
        "--smoke-applescript-transport": verifyAppleScriptTransport,
        "--smoke-applescript-latency": { try await self.measureScriptLatency(notificationCenter: false) },
        "--smoke-notification-center-latency": { try await self.measureScriptLatency(notificationCenter: true) },
      ]
      if arguments.count == 1, let command = arguments.first, let check = scriptChecks[command] {
        Task {
          do {
            try await check()
            exit(0)
          } catch {
            print("AppleScript isolation verification failed:", error)
            exit(1)
          }
        }
        return true
      }
      #if DEBUG
        let commands = ["--smoke-open-browser", "--smoke-selected-text", "--smoke-hit-test",
                        "--smoke-capture", "--smoke-ui-element", "--smoke-static-text",
                        "--smoke-window-id", "--smoke-next-window", "--smoke-previous-window", "--smoke-spatial-focus",
                        "--smoke-dock-swipe"]
      #else
        let commands = ["--smoke-next-window", "--smoke-previous-window", "--smoke-spatial-focus"]
      #endif
      guard let command = arguments.first, commands.contains(command) else { return false }

      Task {
        let options = Array(arguments.dropFirst())
        switch command {
        case "--smoke-next-window", "--smoke-previous-window":
          await HostInput.smokeWindowFocus(previous: command == "--smoke-previous-window", arguments: options)
        case "--smoke-spatial-focus":
          await HostInput.smokeSpatialFocus(arguments: options)
        #if DEBUG
          default: await runDebugSmoke(command, options: options)
        #else
          default: return
          #endif
        }
        NSApp.terminate(nil)
      }
      return true
    }

    private func verifyAppleScriptHost() async throws {
      guard let appleScriptClient, let host = Bundle.main.bundleIdentifier else { throw ServiceIPC.Failure.unavailable }

      let domain = "AppleScriptSmoke.\(UUID())"
      guard let defaults = UserDefaults(suiteName: domain) else { throw ServiceIPC.Failure.unavailable }

      defer { defaults.removePersistentDomain(forName: domain) }
      let settings = ServicePreferences(defaults: defaults, domain: domain)
      let runner = ServiceRunner(
        appleScriptClient: appleScriptClient,
        appleScriptConsent: { settings.appleScriptHostApproved },
        openEditor: {},
      )
      defer { runner.stop() }
      let script = Command.Script(
        kind: .appleScript(variant: .regular),
        source: .inline("if (id of current application) is \"\(host)\" then error number -1\nreturn 17"),
        meta: .init(id: "fixture", name: "Fixture"),
      )
      let steps = [WorkflowRuntime.Step<ServiceRunner.Action>(metadata: script.meta, payload: .appleScript(script))]
      for approved in [false, true, false] {
        settings.setAppleScriptHostApproved(approved)
        do {
          let result = try await runner.execute(steps, id: "fixture", lane: .serial)
          guard approved, result.outcome == .succeeded else { throw ServiceIPC.Failure.workflowFailed }

          print("Signed Service: isolated script succeeded outside the Service host")
        } catch ServiceIPC.Failure.appleScriptHostApprovalRequired where !approved {
          print("Signed Service: blocked without execution-host consent")
        }
      }
    }

    #if DEBUG
      private func runDebugSmoke(_ command: String, options: [String]) async {
        switch command {
        case "--smoke-dock-swipe":
          await HostInput.smokeDockSwipe(arguments: options)
        case "--smoke-open-browser":
          await HostOpen.smokeBrowser(arguments: options)
        case "--smoke-selected-text":
          await HostInput.smokeSelectedText(arguments: options)
        case "--smoke-hit-test":
          await HostInput.smokeHitTest(arguments: options)
        case "--smoke-ui-element":
          await HostInput.smokeUIElement(arguments: options)
        case "--smoke-static-text":
          await HostInput.smokeStaticText(arguments: options)
        case "--smoke-window-id":
          await HostInput.smokeWindowID(arguments: options)
        case "--smoke-capture":
          await HostInput.smokeCapture(arguments: options) { hit in
            let frame = hit.frame
            try await EditorLauncher.open(arguments: [
              "--capture-preview", hit.role?.rawValue ?? "",
              String(Double(frame.minX)), String(Double(frame.minY)),
              String(Double(frame.width)), String(Double(frame.height)),
            ])
          }
        default: return
        }
      }
    #endif
  }
#endif
