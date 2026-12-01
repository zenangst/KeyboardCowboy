import AppKit
import ApplicationServices
import Carbon
import FileSystem
import MachPortSystem
import ModifierRemappingFeature
import OSLog

@MainActor
final class ModifierRemapRuntime {
  private typealias Store = ModifierRemapping.DocumentStore
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ModifierRemapping")
  private let clock = ContinuousClock()
  private let epoch = ContinuousClock.now
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  private var input = ModifierRemapInput()
  private var delivery = ModifierRemapping.OutputDelivery()
  private var tap: MachPortSystem.EventTap?
  private var watch: Task<Void, Never>?
  private var timer: Task<Void, Never>?
  private var recovery: Task<Void, Never>?
  private var boundaries: [any NSObjectProtocol] = []
  private var snapshot: Store.Snapshot?
  private var mayRecover = true

  func startObserving() {
    guard watch == nil else { return }

    let url = Store.defaultURL()
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let observer = try FileSystem.FileObserver(at: url)
      watch = Task { [weak self] in
        defer { observer.cancel() }
        guard !Task.isCancelled else { return }

        await self?.reload(from: url)
        for await _ in observer.changes {
          guard !Task.isCancelled else { return }

          await self?.reload(from: url)
        }
      }
      boundaries = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map { name in
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self, self.tap != nil || self.recovery != nil else { return }

            self.recoverAndStopTap()
            self.log.info("Modifier remapping stopped for sleep or session switch; relaunch to resume.")
          }
        }
      }
    } catch {
      log.error("Could not observe modifier-remaps.json.")
    }
  }

  func stop() {
    watch?.cancel()
    watch = nil
    for observer in boundaries { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    boundaries = []
    recoverAndStopTap()
  }

  @concurrent private static func load(from url: URL) async throws -> Store.Snapshot {
    try Store.load(from: url)
  }

  private func reload(from url: URL) async {
    let latest: Store.Snapshot
    do {
      latest = try await Self.load(from: url)
    } catch {
      guard !Task.isCancelled else { return }

      snapshot = nil
      do { try replace(with: nil) }
      catch { recoverAndStopTap() }
      log.error("Modifier remapping suspended: could not read the saved rule.")
      return
    }
    guard !Task.isCancelled, latest != snapshot else { return }

    snapshot = latest
    mayRecover = true
    let rule = ModifierRemapInput.supportedRule(in: latest.document)
    do {
      try replace(with: rule)
      if latest.document.mapping?.isEnabled == true, rule == nil {
        log.info("Only Escape tap / Left Control hold is supported by the experimental Service remap.")
      }
    } catch {
      recoverAndStopTap()
      log.error("Modifier remapping suspended: could not apply the saved rule.")
    }
  }

  private func replace(with rule: ModifierRemapping.Rule?) throws {
    recovery?.cancel()
    recovery = nil
    if input.session.rule != rule {
      timer?.cancel()
      timer = nil
      try send(input.session.updateRule(rule))
    }
    // Keep an installed tap in passthrough after disable so the eventual up
    // for a source down that we swallowed can still be discarded.
    if rule != nil, tap == nil { try startTap() }
  }

  private func startTap() throws {
    guard recoverOutput() else { throw ModifierRemapping.OutputDelivery.Failure.recoveryRequired }
    guard CGPreflightListenEventAccess(), CGPreflightPostEventAccess() else {
      _ = input.session.updateRule(nil)
      log.info("Modifier remap inactive: grant Input Monitoring and Accessibility to the Service, then relaunch.")
      return
    }
    guard !IsSecureEventInputEnabled() else {
      _ = input.session.updateRule(nil)
      log.info("Modifier remap inactive: Secure Event Input is enabled.")
      return
    }

    refreshPhysicalState()
    let tap = MachPortSystem.EventTap(
      syntheticSignature: KeyboardActivation.syntheticSignature,
      handler: { [weak self] event in
        let forwards = MainActor.assumeIsolated { self?.receive(event) ?? true }
        return forwards ? .passThrough : .suppress
      },
      onDisruption: { [weak self] reason in
        MainActor.assumeIsolated { self?.disrupted(reason) }
      },
    )
    try tap.start()
    self.tap = tap
    log.info("Experimental Escape tap / Left Control hold tap installed.")
  }

  private func receive(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    guard let code = UInt16(exactly: event.keyCode) else { return true }

    // Ignore events generated by the Service's other input executors, too.
    guard event.event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier)
    else { return true }

    if input.session.rule != nil, IsSecureEventInputEnabled() {
      recoverAndStopTap()
      return true
    }
    do {
      let decision = try input.receive(code: code, type: event.type, repeat: event.isRepeat,
                                       flags: event.event.flags, at: epoch.duration(to: clock.now))
      try send(decision.output)
      scheduleHold()
      guard decision.forwardsInput else { return false }

      if input.logicalControl { event.event.flags = input.forwardedFlags }
      return true
    } catch {
      recoverAndStopTap()
      log.error("Modifier remapping stopped after ambiguous input or output failure.")
      return true
    }
  }

  private func scheduleHold() {
    guard let deadline = input.session.holdDeadline else {
      timer?.cancel()
      timer = nil
      return
    }
    guard timer == nil else { return }

    timer = Task { [weak self, clock, epoch] in
      do { try await clock.sleep(until: epoch.advanced(by: deadline)) }
      catch { return }
      guard let self, !Task.isCancelled else { return }

      timer = nil
      guard tap?.isEnabled == true, !IsSecureEventInputEnabled() else {
        recoverAndStopTap()
        return
      }

      do { try send(input.session.advance(to: epoch.duration(to: clock.now))) }
      catch {
        recoverAndStopTap()
        log.error("Modifier remapping stopped after hold output failed.")
      }
    }
  }

  private func send(_ events: [ModifierRemapping.Event]) throws {
    try delivery.send(events, using: submit)
  }

  private func submit(_ event: ModifierRemapping.Event) throws {
    try input.submit(event) { event, flags in
      try poster.post(keyCode: event.keyCode, action: event.phase == .up ? .up : .down,
                      flags: flags, tapLocation: .cgSessionEventTap)
    }
  }

  private func recoverOutput() -> Bool {
    do {
      try delivery.recover(using: submit)
      return true
    } catch {
      log.error("Could not submit modifier cleanup. Press and release physical Left Control if it stays active.")
      return false
    }
  }

  private func refreshPhysicalState() {
    let held = Set([ModifierRemapInput.source, ModifierRemapInput.control.keyCode].filter {
      CGEventSource.keyState(.hidSystemState, key: $0)
    })
    input.reset(held: held, flags: CGEventSource.flagsState(.hidSystemState))
  }

  private func recoverAndStopTap() {
    timer?.cancel()
    timer = nil
    recovery?.cancel()
    recovery = nil
    tap?.stop()
    tap = nil
    refreshPhysicalState()
    _ = input.session.updateRule(nil)
    _ = recoverOutput()
  }

  private func disrupted(_ reason: MachPortSystem.EventTap.Disruption) {
    let rule = input.session.rule
    recoverAndStopTap()
    log.info("Modifier remap tap disrupted; cleared its press state.")
    guard reason == .timeout, mayRecover, let rule else { return }

    mayRecover = false
    recovery = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }

      do { try replace(with: rule) }
      catch {
        recoverAndStopTap()
        log.error("Modifier remap tap recovery failed.")
      }
    }
  }
}
