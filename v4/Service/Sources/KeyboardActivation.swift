import AppKit
import ApplicationServices
import Configuration
import KeyboardTriggers
import MachPortSystem
import OSLog

@MainActor
final class KeyboardActivation {
  static let syntheticSignature: Int64 = 0x4B43_5634
  private static let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "KeyboardActivation")
  private var tap: MachPortSystem.EventTap?
  private var pending: Task<Void, Never>?

  func replace(
    from document: ConfigurationDocument?,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) {
    stop()
    guard let file = document?.file, !file.requiresActivationReview,
          let route = file.keyboardActivation() else { return }
    guard checkPermissions() else { return }

    let flags = route.chord.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
      switch modifier {
      case .command: flags.insert(.maskCommand)
      case .control: flags.insert(.maskControl)
      case .option: flags.insert(.maskAlternate)
      case .shift: flags.insert(.maskShift)
      }
    }
    let matcher = KeyboardTriggers.Matcher(rules: [.init(
      workflowID: route.workflowID,
      signature: .init(keyCode: route.chord.keyCode, flags: flags.rawValue),
      passthrough: true,
      allowRepeat: false,
    )])
    let tap = MachPortSystem.EventTap(
      configuration: .init(
        placement: .tailAppendEventTap,
        options: .listenOnly,
        eventMask: 1 << CGEventType.keyDown.rawValue,
      ),
      syntheticSignature: Self.syntheticSignature,
      handler: { [weak self] event in
        MainActor.assumeIsolated {
          guard let self, event.type == .keyDown, !event.isRepeat,
                let signature = KeyboardTriggers.Signature(
                  eventKeyCode: event.keyCode, flags: event.event.flags.intersection(Self.modifiers).rawValue,
                ),
                let workflowID = matcher.match(signature, frontmostBundleIdentifier: nil) else { return }

          self.enqueue(workflowID, run: run)
        }
        return .passThrough
      },
      onDisruption: { [weak self] _ in
        MainActor.assumeIsolated {
          self?.stop()
          self?.log.info("Keyboard observation stopped after disruption.")
        }
      },
    )
    do {
      try tap.start()
      self.tap = tap
      log.info("Keyboard activation trigger installed.")
    } catch {
      log.error("Keyboard observation could not start.")
    }
  }

  func stop() {
    tap?.stop()
    tap = nil
    pending?.cancel()
    pending = nil
  }

  private func enqueue(_ id: String, run: @escaping @MainActor (String, pid_t) async -> Void) {
    guard pending == nil, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }

    pending = Task { [weak self] in
      defer { if !Task.isCancelled { self?.pending = nil } }
      guard let self, !Task.isCancelled, checkPermissions() else { return }

      await run(id, pid)
    }
  }

  private func checkPermissions() -> Bool {
    guard CGPreflightListenEventAccess(), AXIsProcessTrusted() else {
      stop()
      log.info("Keyboard activation inactive: Input Monitoring or Accessibility permission is missing.")
      return false
    }

    return true
  }
}
