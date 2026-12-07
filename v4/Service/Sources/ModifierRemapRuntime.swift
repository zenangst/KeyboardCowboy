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
  private let keyboard: KeyboardActivation
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  private var input = ModifierRemapInput()
  private var delivery = ModifierRemapping.OutputDelivery()
  private var watch: Task<Void, Never>?
  private var timer: Task<Void, Never>?
  private var recovery: Task<Void, Never>?
  private var quitTimeout: Task<Void, Never>?
  private var quitReply: (() -> Void)?
  private var boundaries: [any NSObjectProtocol] = []
  private var snapshot: Store.Snapshot?
  private var mayRecover = true

  init(keyboard: KeyboardActivation) {
    self.keyboard = keyboard
  }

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
            guard let self, self.keyboard.isRemapping || self.recovery != nil else { return }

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
    quitTimeout?.cancel()
    quitTimeout = nil
    quitReply = nil
    stopObserving()
    recoverAndStopTap()
  }

  /// Release logical output now, but keep the active tap until the source
  /// key-up arrives (or AppKit must be allowed to finish quitting).
  func prepareToQuit(reply: @escaping () -> Void) -> Bool {
    guard quitReply == nil else { return true }

    stopObserving()
    clearPressState()
    guard keyboard.isRemappingTapEnabled, input.session.awaitsSuppressedRelease else {
      keyboard.stopRemapping()
      return false
    }

    quitReply = reply
    quitTimeout = Task { [weak self, clock] in
      do { try await clock.sleep(for: .seconds(5)) }
      catch { return }
      self?.finishQuit()
    }
    return true
  }

  private func finishQuit() {
    guard let reply = quitReply else { return }

    quitReply = nil
    quitTimeout?.cancel()
    quitTimeout = nil
    keyboard.stopRemapping()
    reply()
  }

  private func stopObserving() {
    watch?.cancel()
    watch = nil
    for observer in boundaries { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    boundaries = []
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
      keyboard.cancelPeek()
      timer?.cancel()
      timer = nil
      try send(input.session.updateRule(rule))
    }
    if rule != nil {
      if !keyboard.isRemapping { try startTap() }
    } else if !input.session.awaitsSuppressedRelease {
      keyboard.stopRemapping()
    }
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
    try keyboard.startRemapping(
      remap: { [weak self] event in self?.receive(event) ?? true },
      onDisruption: { [weak self] reason in self?.disrupted(reason) },
    )
    log.info("Experimental Escape tap / Left Control hold tap installed.")
  }

  private func receive(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    if quitReply != nil {
      guard event.keyCode == Int64(ModifierRemapInput.source) else { return true }

      // A held Escape can generate a down marked as fresh. Do not let it
      // through just because it lacks the autorepeat flag.
      if event.type == .keyUp {
        Task { [weak self] in self?.finishQuit() }
      }
      return event.type != .keyUp && event.type != .keyDown
    }

    if input.session.rule != nil, IsSecureEventInputEnabled() {
      recoverAndStopTap()
      return true
    }
    do {
      let poster = self.poster
      let forwards = try input.route(event, at: epoch.duration(to: clock.now), delivery: &delivery) {
        try Self.post($0, flags: $1, using: poster)
      }
      scheduleHold()
      if input.session.rule == nil, !input.session.awaitsSuppressedRelease {
        // Let this event finish routing before downgrading the tap.
        Task { [weak self] in
          guard let self, input.session.rule == nil, !input.session.awaitsSuppressedRelease else { return }

          keyboard.stopRemapping()
        }
      }
      return forwards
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
      guard keyboard.isRemappingTapEnabled, !IsSecureEventInputEnabled() else {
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
    let poster = self.poster
    try input.submit(event) { try Self.post($0, flags: $1, using: poster) }
  }

  private static func post(
    _ event: ModifierRemapping.Event, flags: CGEventFlags, using poster: MachPortSystem.KeyboardEventPoster,
  ) throws {
    try poster.post(keyCode: event.keyCode, action: event.phase == .up ? .up : .down,
                    flags: flags, tapLocation: .cgSessionEventTap)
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

  private func clearPressState() {
    timer?.cancel()
    timer = nil
    recovery?.cancel()
    recovery = nil
    refreshPhysicalState()
    _ = input.session.updateRule(nil)
    _ = recoverOutput()
  }

  private func recoverAndStopTap() {
    clearPressState()
    keyboard.stopRemapping()
  }

  private func disrupted(_ reason: MachPortSystem.EventTap.Disruption) {
    if quitReply != nil {
      Task { [weak self] in self?.finishQuit() }
      return
    }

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
