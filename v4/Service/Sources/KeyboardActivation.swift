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
  private(set) var isRemapping = false
  private var binding: (matcher: KeyboardTriggers.Matcher, run: @MainActor (String, pid_t) async -> Void)?
  private var pending: Task<Void, Never>?

  var isRemappingTapEnabled: Bool { isRemapping && tap?.isEnabled == true }

  func replace(
    from document: ConfigurationDocument?, activeModeID: String?,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) {
    stop()
    guard let file = document?.file, !file.requiresActivationReview else { return }

    let routes = file.keyboardActivations(activeModeID: activeModeID)
    guard !routes.isEmpty, checkPermissions() else { return }

    let rules = routes.map { route in
      let flags = route.chord.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
        switch modifier {
        case .command: flags.insert(.maskCommand)
        case .control: flags.insert(.maskControl)
        case .option: flags.insert(.maskAlternate)
        case .shift: flags.insert(.maskShift)
        }
      }
      return KeyboardTriggers.Rule(
        workflowID: route.workflowID,
        signature: .init(keyCode: route.chord.keyCode, flags: flags.rawValue),
        allowedBundleIdentifiers: route.chord.bundleIdentifier.map { [$0] } ?? [],
        disallowedBundleIdentifiers: route.excludedBundleIdentifiers,
        passthrough: true,
        allowRepeat: false,
      )
    }
    binding = (KeyboardTriggers.Matcher(rules: rules), run)
    startListening()
  }

  /// A single tap is installed at a time. Its callback routes physical input
  /// through remapping before trying any workflow binding.
  func startRemapping(
    remap: @escaping @MainActor (MachPortSystem.InterceptedEvent) -> Bool,
    onDisruption: @escaping @MainActor (MachPortSystem.EventTap.Disruption) -> Void,
  ) throws {
    guard !isRemapping else { return }

    stopTap()
    let tap = MachPortSystem.EventTap(
      syntheticSignature: Self.syntheticSignature,
      handler: { [weak self] event in
        let forwards = MainActor.assumeIsolated {
          Self.route(event, remap: remap) { event in
            // A fail-open remap may have stopped this tap during the callback.
            guard let self, self.isRemapping else { return }

            self.match(event)
          }
        }
        return forwards ? .passThrough : .suppress
      },
      onDisruption: { reason in MainActor.assumeIsolated { onDisruption(reason) } },
    )
    do {
      try tap.start()
      self.tap = tap
      isRemapping = true
    } catch {
      startListening()
      throw error
    }
  }

  func stopRemapping() {
    guard isRemapping else { return }

    stopTap()
    isRemapping = false
    startListening()
  }

  private func startListening() {
    guard tap == nil, binding != nil else { return }

    let tap = MachPortSystem.EventTap(
      configuration: .init(
        placement: .tailAppendEventTap,
        options: .listenOnly,
        eventMask: 1 << CGEventType.keyDown.rawValue,
      ),
      syntheticSignature: Self.syntheticSignature,
      handler: { [weak self] event in
        MainActor.assumeIsolated {
          _ = Self.route(event, remap: { _ in true }) { self?.match($0) }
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

  static func route(
    _ event: MachPortSystem.InterceptedEvent,
    remap: (MachPortSystem.InterceptedEvent) -> Bool,
    match: (MachPortSystem.InterceptedEvent) -> Void,
  ) -> Bool {
    // The EventTap already excludes its signature. Also bypass events posted
    // by other Service input executors, which can use different signatures.
    guard event.event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier)
    else { return true }
    guard remap(event) else { return false }

    if event.type == .keyDown, !event.isRepeat { match(event) }
    return true
  }

  static func signature(for event: MachPortSystem.InterceptedEvent) -> KeyboardTriggers.Signature? {
    .init(eventKeyCode: event.keyCode, flags: event.event.flags.intersection(modifiers).rawValue)
  }

  private func match(_ event: MachPortSystem.InterceptedEvent) {
    guard pending == nil, let binding, let signature = Self.signature(for: event),
          let app = NSWorkspace.shared.frontmostApplication,
          let id = binding.matcher.match(signature, frontmostBundleIdentifier: app.bundleIdentifier) else { return }

    enqueue(id, pid: app.processIdentifier, run: binding.run)
  }

  /// Stop workflow matching independently of the remaps file and active tap.
  func stop() {
    binding = nil
    if !isRemapping { stopTap() }
    pending?.cancel()
    pending = nil
  }

  private func stopTap() {
    tap?.stop()
    tap = nil
  }

  private func enqueue(_ id: String, pid: pid_t, run: @escaping @MainActor (String, pid_t) async -> Void) {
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
