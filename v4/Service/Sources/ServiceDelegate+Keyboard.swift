import AppKit
import OSLog
import ServiceIPC

extension ServiceDelegate {
  func runKeyboard(_ id: String, pid: pid_t) async {
    do throws(ServiceIPC.Failure) {
      let outcome = try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: pid),
      )
      log.info("Keyboard activation finished: \(outcome.rawValue, privacy: .public)")
    } catch {
      log.info("Keyboard activation did not run: \(error.rawValue, privacy: .public)")
    }
  }

  func runKeyboardMenu(_ id: String, application: NSRunningApplication) async {
    do throws(ServiceIPC.Failure) {
      let outcome = try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: application.processIdentifier),
        matchedApplication: application,
      )
      log.info("Keyboard menu activation finished: \(outcome.rawValue, privacy: .public)")
    } catch {
      log.info("Keyboard menu activation did not run: \(error.rawValue, privacy: .public)")
    }
  }

  func runKeyboardWindow(_ id: String, application: NSRunningApplication, window: CGWindowID) async {
    log.notice("Window-bound keyboard activation dispatched")
    do throws(ServiceIPC.Failure) {
      let outcome = try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: application.processIdentifier),
        matchedApplication: application,
        matchedWindowID: window,
      )
      log.notice("Window-bound keyboard activation finished: \(outcome.rawValue, privacy: .public)")
    } catch {
      log.notice("Window-bound keyboard activation did not run: \(error.rawValue, privacy: .public)")
    }
  }

  func runInactive(_ id: String, app: NSRunningApplication, generation: UUID) async {
    do throws(ServiceIPC.Failure) {
      _ = try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
        inactiveGeneration: generation,
      )
    } catch {
      log.info("Inactive fallback did not run: \(error.rawValue, privacy: .public)")
    }
  }
}
