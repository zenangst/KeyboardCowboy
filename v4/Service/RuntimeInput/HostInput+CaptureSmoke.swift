#if DEBUG
  import AccessibilitySystem
  import ApplicationServices
  import OSLog

  @MainActor
  package extension HostInput {
    static func smokeCapture(
      arguments: [String],
      showInEditor: @MainActor (CapturedElement) async throws -> Void,
    ) async {
      let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "CaptureSmoke")
      guard canCapture(arguments, log: log) else { return }

      let session = CaptureSession(signature: 0x4B43_5634)
      let (finished, completion) = AsyncStream<Void>.makeStream()
      var captured: CapturedElement?
      defer { session.stop() }
      do {
        try session.start(onResult: { result in
          if let hit = captureResult(result, log: log) { captured = hit }
          completion.finish()
        }, onDisruption: { _ in
          log.error("Capture tap disrupted")
          completion.finish()
        }, onCancel: {
          log.notice("Capture cancelled")
          completion.finish()
        })
      } catch {
        log.error("Could not start capture tap")
        return
      }

      let timeout = Task {
        do {
          try await Task.sleep(for: .seconds(15))
          session.stop()
          log.notice("Capture timed out")
          completion.finish()
        } catch {}
      }
      defer { timeout.cancel() }
      log.notice("Command-click a test control within 15 seconds, or press Escape")
      var iterator = finished.makeAsyncIterator()
      _ = await iterator.next()
      session.stop()
      timeout.cancel()
      if arguments == ["--show-in-editor"], let captured {
        do {
          try await showInEditor(captured)
          log.notice("Opened capture preview in Editor")
        } catch {
          log.error("Could not open capture preview in Editor")
        }
      }
    }

    private static func canCapture(_ arguments: [String], log: Logger) -> Bool {
      guard arguments.isEmpty || arguments == ["--show-in-editor"] else {
        log.notice("Expected --smoke-capture [--show-in-editor]")
        return false
      }
      guard AXIsProcessTrusted() else {
        log.notice("Accessibility trusted: false")
        return false
      }
      guard CGPreflightListenEventAccess() else {
        log.notice("Input Monitoring unavailable")
        return false
      }

      return true
    }

    private static func captureResult(_ result: Result<CapturedElement, any Error>, log: Logger) -> CapturedElement? {
      switch result {
      case let .success(hit):
        log
          .notice(
            """
            Captured role: \(hit.role?.rawValue ?? "unavailable", privacy: .public); AX frame: \
            \(String(describing: hit.frame), privacy: .public)
            """,
          )
        return hit
      case let .failure(error):
        if let failure = error as? AccessibilitySystem.Failure {
          log
            .error(
              """
              Capture failed: \(failure.operation, privacy: .public) \
              \(String(describing: failure.kind), privacy: .public)
              """,
            )
        } else {
          log.error("Capture failed")
        }
      }
      return nil
    }
  }
#endif
