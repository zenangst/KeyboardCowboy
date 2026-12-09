import AppKit
import ApplicationServices
import Carbon
import FileSystem
import MachPortSystem
import ModifierRemappingFeature
import Observation
import OSLog

@MainActor
@Observable
final class ModifierRemapRuntime {
  private typealias Store = ModifierRemapping.DocumentStore
  private typealias LayerStore = ModifierRemapping.LayerDocumentStore
  private static let v3BundleID = "com.zenangst.Keyboard-Cowboy"
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ModifierRemapping")
  private let clock = ContinuousClock()
  private let epoch = ContinuousClock.now
  private let keyboard: KeyboardActivation
  private let isV3Running: () -> Bool
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  private var input = ModifierRemapInput()
  private var delivery = ModifierRemapping.OutputDelivery()
  private var layerInput = MomentaryLayerInput()
  private var watch: Task<Void, Never>?
  private var layerWatch: Task<Void, Never>?
  private var layerSnapshot: LayerStore.Snapshot?
  private var timer: Task<Void, Never>?
  private var recovery: Task<Void, Never>?
  private var quitTimeout: Task<Void, Never>?
  private var quitReply: (() -> Void)?
  private var boundaries: [any NSObjectProtocol] = []
  private var runningApplications: NSKeyValueObservation?
  private var snapshot: Store.Snapshot?
  private var mayRecover = true

  private(set) var status = "Modifier remaps are off"
  private(set) var isDraining = false
  var isOptedIn: Bool { watch != nil }
  private(set) var layerStatus = "Momentary layer is off"
  private(set) var isLayerDraining = false
  var isLayerOptedIn: Bool { layerWatch != nil }
  private var wantsTap: Bool { input.session.rule != nil || layerInput.layer != nil }
  private var awaitsSuppressedRelease: Bool {
    input.session.awaitsSuppressedRelease || layerInput.awaitsSuppressedRelease
  }

  init(keyboard: KeyboardActivation, isV3Running: @escaping () -> Bool = { ModifierRemapRuntime.v3IsRunning }) {
    self.keyboard = keyboard
    self.isV3Running = isV3Running
  }

  func enable(from url: URL = ModifierRemapping.DocumentStore.defaultURL()) {
    guard !isOptedIn, !isDraining else { return }
    guard !isV3Running() else {
      status = "Quit Keyboard Cowboy v3 before enabling modifier remaps"
      log.info("\(self.status, privacy: .public)")
      return
    }

    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      watch = try observe(url) { [weak self] in await self?.reload(from: url) }
      status = "Reading the saved modifier remap…"
      observeBoundaries()
    } catch {
      status = "Could not watch the saved modifier remap"
      log.error("Could not observe modifier-remaps.json.")
    }
  }

  func disable(reason: String = "Modifier remaps are off") {
    watch?.cancel()
    watch = nil
    snapshot = nil
    let cleanedUp = clearEscapePressState()
    finishOrDrain()
    status = cleanedUp ? reason : "Press and release Left Control if it stays active"
  }

  func enableLayer(from url: URL = ModifierRemapping.LayerDocumentStore.defaultURL()) {
    guard !isLayerOptedIn, !isLayerDraining else { return }
    guard !isV3Running() else {
      layerStatus = "Quit Keyboard Cowboy v3 before enabling the momentary layer"
      return
    }
    do {
      layerWatch = try observe(url) { [weak self] in await self?.reloadLayer(from: url) }
      layerStatus = "Reading the saved momentary layer…"
      observeBoundaries()
    } catch {
      layerStatus = "Could not watch the saved momentary layer"
    }
  }

  func disableLayer(reason: String = "Momentary layer is off") {
    layerWatch?.cancel()
    layerWatch = nil
    layerSnapshot = nil
    let cleanedUp = replaceLayer(with: nil)
    layerStatus = cleanedUp ? reason : "Momentary layer stopped: keypad cleanup failed"
  }

  private func observe(_ url: URL, reload: @escaping @MainActor () async -> Void) throws -> Task<Void, Never> {
    let observer = try FileSystem.FileObserver(at: url)
    return Task {
      defer { observer.cancel() }
      guard !Task.isCancelled else { return }

      await reload()
      for await _ in observer.changes {
        guard !Task.isCancelled else { return }

        await reload()
      }
    }
  }

  private static var v3IsRunning: Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: v3BundleID).contains { !$0.isTerminated }
  }

  private func observeBoundaries() {
    guard boundaries.isEmpty else { return }

    let names = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
    boundaries = names.map { name in
      NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.keyboard.isRemapping || self.recovery != nil else { return }

          self.recoverAndStopTap("Modifier remaps stopped for sleep or session switch")
        }
      }
    }
    boundaries.append(NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.layerFocusChanged(to: Self.target(for: app)) }
    })
    // App launch notifications omit LSUIElement apps such as v3.
    runningApplications = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, self.isV3Running() else { return }

        if self.isLayerOptedIn {
          self.disableLayer(reason: "Momentary layer turned off because Keyboard Cowboy v3 launched")
        }
        if self.isOptedIn {
          self.disable(reason: "Modifier remaps turned off because Keyboard Cowboy v3 launched")
        }
      }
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
    removeBoundaryObservers()
    clearPressState()
    finishOrDrain()
    guard keyboard.isRemappingTapEnabled, awaitsSuppressedRelease else {
      stopTap()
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
    stopTap()
    reply()
  }

  private func stopObserving() {
    watch?.cancel()
    watch = nil
    snapshot = nil
    layerWatch?.cancel()
    layerWatch = nil
    layerSnapshot = nil
  }

  private func removeBoundaryObservers() {
    for observer in boundaries { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    boundaries = []
    runningApplications?.invalidate()
    runningApplications = nil
  }

  @concurrent private static func load(from url: URL) async throws -> Store.Snapshot {
    try Store.load(from: url)
  }

  @concurrent private static func loadLayer(from url: URL) async throws -> LayerStore.Snapshot {
    try LayerStore.load(from: url)
  }

  private func reloadLayer(from url: URL) async {
    do {
      let latest = try await Self.loadLayer(from: url)
      guard !Task.isCancelled, latest != layerSnapshot else { return }

      layerSnapshot = latest
      guard let layer = latest.document.mapping?.enabledLayer else {
        layerStatus = "Save an enabled Quote / keypad layer"
        if !replaceLayer(with: nil) { layerStatus = "Momentary layer stopped: keypad cleanup failed" }
        return
      }
      guard MomentaryLayerInput.supports(layer) else {
        layerStatus = "Only Quote with ANSI letters mapped to keypad digits is supported"
        if !replaceLayer(with: nil) { layerStatus = "Momentary layer stopped: keypad cleanup failed" }
        return
      }
      if let blocked = activationBlocker {
        layerStatus = blocked
        if !replaceLayer(with: nil) { layerStatus = "Momentary layer stopped: keypad cleanup failed" }
        return
      }
      guard replaceLayer(with: layer) else {
        layerStatus = "Momentary layer stopped: keypad cleanup failed"
        return
      }
      do {
        if !keyboard.isRemappingTapEnabled { try startTap() }
        layerStatus = "Quote / keypad layer is active"
      } catch {
        _ = replaceLayer(with: nil)
        layerStatus = "Could not start the keyboard tap for the momentary layer"
      }
    } catch {
      guard !Task.isCancelled else { return }

      layerSnapshot = nil
      layerStatus = replaceLayer(with: nil)
        ? "Could not read the saved momentary layer"
        : "Momentary layer stopped: keypad cleanup failed"
    }
  }

  private func reload(from url: URL) async {
    let latest: Store.Snapshot
    do {
      latest = try await Self.load(from: url)
    } catch {
      guard !Task.isCancelled else { return }

      snapshot = nil
      do {
        try replace(with: nil)
        status = "Could not read the saved modifier remap"
      } catch { recoverAndStopTap("Could not read the saved modifier remap") }
      return
    }
    guard !Task.isCancelled, latest != snapshot else { return }

    snapshot = latest
    mayRecover = true
    let rule = ModifierRemapInput.supportedRule(in: latest.document)
    do {
      try replace(with: rule)
      if rule == nil {
        status = latest.document.mapping?.isEnabled == true
          ? "Only Escape tap / Left Control hold is supported"
          : "Save an enabled Escape tap / Left Control hold remap in the editor"
      }
    } catch {
      recoverAndStopTap("Could not apply the saved modifier remap")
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
      if let blocked = activationBlocker {
        _ = input.session.updateRule(nil)
        status = blocked
        finishOrDrain()
        return
      }
      if !keyboard.isRemappingTapEnabled { try startTap() }
      status = "Escape tap / Left Control hold is active"
    } else {
      finishOrDrain()
    }
  }

  private var activationBlocker: String? {
    if isV3Running() { return "Quit Keyboard Cowboy v3, then disable and re-enable remapping" }
    if !CGPreflightListenEventAccess() || !CGPreflightPostEventAccess() {
      return "Remapping needs Input Monitoring and Accessibility"
    }
    if IsSecureEventInputEnabled() { return "Remapping paused by Secure Event Input" }
    return nil
  }

  private func startTap() throws {
    guard recoverOutput() else { throw ModifierRemapping.OutputDelivery.Failure.recoveryRequired }
    refreshPhysicalState()
    if keyboard.isRemapping { keyboard.stopRemapping() }
    try keyboard.startRemapping(
      remap: { [weak self] event in self?.receive(event) ?? true },
      onDisruption: { [weak self] reason in self?.disrupted(reason) },
    )
    log.info("Shared keyboard remapping tap installed.")
  }

  private func receive(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    if wantsTap, IsSecureEventInputEnabled() {
      pauseAndDrain("Remapping paused by Secure Event Input")
    }
    let now = epoch.duration(to: clock.now)
    let forwards: Bool
    do {
      let poster = self.poster
      let decision = try Self.route(
        event, at: now, escape: &input, escapeDelivery: &delivery, drainingEscape: isDraining,
        layer: &layerInput, frontmost: { Self.target(for: NSWorkspace.shared.frontmostApplication) },
        postEscape: { try Self.post($0, flags: $1, using: poster) }, postLayer: layerPoster,
      )
      forwards = decision.forwards
      if decision.failed { layerStatus = "Momentary layer stopped after contested input or output failure" }
    } catch {
      pauseAndDrain("Modifier remaps stopped after ambiguous input or output failure")
      return true
    }
    scheduleHold()
    updateDrainState()
    if !wantsTap, !awaitsSuppressedRelease {
      // Let the current callback return its disposition before replacing the tap.
      Task { [weak self] in
        guard let self, !wantsTap, !awaitsSuppressedRelease else { return }

        if quitReply != nil { finishQuit() } else { stopTap() }
      }
    }
    return forwards
  }

  nonisolated static func route(
    _ event: MachPortSystem.InterceptedEvent, at time: Duration,
    escape: inout ModifierRemapInput, escapeDelivery: inout ModifierRemapping.OutputDelivery,
    drainingEscape: Bool, layer: inout MomentaryLayerInput, frontmost: () -> MomentaryLayerInput.Target?,
    postEscape: (ModifierRemapping.Event, CGEventFlags) throws -> Void, postLayer: MomentaryLayerInput.Post,
  ) throws -> (forwards: Bool, failed: Bool) {
    if escape.session.rule != nil || drainingEscape {
      guard try escape.route(event, at: time, draining: drainingEscape, delivery: &escapeDelivery, post: postEscape)
      else { return (false, false) }
    }
    guard layer.layer != nil || layer.awaitsSuppressedRelease else { return (true, false) }

    return layer.route(event, at: time, frontmost: layer.layer == nil ? nil : frontmost(), post: postLayer)
  }

  private func replaceLayer(with layer: ModifierRemapping.MomentaryLayer?) -> Bool {
    let cleanedUp = layerInput.replace(with: layer, flags: cleanupFlags, post: layerPoster)
    if let layer, cleanedUp {
      let held = layerInput.baselineKeys(for: layer).filter { CGEventSource.keyState(.hidSystemState, key: $0) }
      layerInput.reset(held: held)
    }
    finishOrDrain()
    return cleanedUp
  }

  private func layerFocusChanged(to target: MomentaryLayerInput.Target?) {
    guard let previous = layerInput.target, previous != target, let layer = layerInput.layer else { return }

    if !layerInput.replace(with: layer, flags: cleanupFlags, post: layerPoster) {
      layerStatus = "Momentary layer stopped: keypad cleanup failed"
      finishOrDrain()
    }
  }

  private var cleanupFlags: CGEventFlags {
    input.session.rule != nil ? input.forwardedFlags : CGEventSource.flagsState(.hidSystemState)
  }

  private static func target(for app: NSRunningApplication?) -> MomentaryLayerInput.Target? {
    guard let app, !app.isTerminated, let launchDate = app.launchDate else { return nil }
    return .init(pid: app.processIdentifier, launchDate: launchDate)
  }

  private var layerPoster: MomentaryLayerInput.Post {
    let poster = self.poster
    return { edge, flags, target in
      guard Self.target(for: NSRunningApplication(processIdentifier: target.pid)) == target else {
        if edge.phase == .up { return }
        throw LayerPostFailure.targetUnavailable
      }
      if edge.phase == .down, MomentaryLayerInput.keypadDigits.contains(edge.keyCode),
         CGEventSource.keyState(.hidSystemState, key: edge.keyCode) {
        throw LayerPostFailure.physicalKeyHeld
      }
      guard CGPreflightPostEventAccess() else { throw LayerPostFailure.permissionLost }
      try poster.createEvent(
        keyCode: edge.keyCode, action: edge.phase == .up ? .up : .down, flags: flags,
        isRepeat: edge.phase == .repeated,
      ).postToPid(target.pid)
    }
  }

  private enum LayerPostFailure: Error { case targetUnavailable, physicalKeyHeld, permissionLost }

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
        recoverAndStopTap("Modifier remaps stopped because keyboard input is unavailable")
        return
      }

      do { try send(input.session.advance(to: epoch.duration(to: clock.now))) }
      catch {
        recoverAndStopTap("Modifier remaps stopped after hold output failed")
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

  @discardableResult
  private func clearPressState() -> Bool {
    let layerCleanedUp = layerInput.replace(with: nil, flags: cleanupFlags, post: layerPoster)
    if !layerCleanedUp { layerStatus = "Momentary layer stopped: keypad cleanup failed" }
    return clearEscapePressState()
  }

  private func clearEscapePressState() -> Bool {
    timer?.cancel()
    timer = nil
    recovery?.cancel()
    recovery = nil
    refreshPhysicalState()
    _ = input.session.updateRule(nil)
    return recoverOutput()
  }

  private func finishOrDrain() {
    updateDrainState()
    if !wantsTap, !isDraining, !isLayerDraining { stopTap() }
  }

  private func updateDrainState() {
    let hasTap = keyboard.isRemappingTapEnabled
    isDraining = hasTap && input.session.rule == nil && input.session.awaitsSuppressedRelease
    isLayerDraining = hasTap && layerInput.layer == nil && layerInput.awaitsSuppressedRelease
  }

  private func stopTap() {
    isDraining = false
    isLayerDraining = false
    keyboard.stopRemapping()
    if !isOptedIn, !isLayerOptedIn { removeBoundaryObservers() }
  }

  private func recoverAndStopTap(_ message: String? = nil) {
    if let message, isLayerOptedIn { layerStatus = message }
    let cleanedUp = clearPressState()
    stopTap()
    if let message {
      status = cleanedUp ? message : "Press and release Left Control if it stays active"
      log.info("\(message, privacy: .public)")
    }
  }

  private func pauseAndDrain(_ message: String) {
    if isLayerOptedIn { layerStatus = message }
    status = clearPressState() ? message : "Press and release Left Control if it stays active"
    finishOrDrain()
    log.info("\(message, privacy: .public)")
  }

  private func disrupted(_ reason: MachPortSystem.EventTap.Disruption) {
    if quitReply != nil {
      Task { [weak self] in self?.finishQuit() }
      return
    }

    let rule = input.session.rule
    recoverAndStopTap("Modifier remap keyboard tap was interrupted")
    guard reason == .timeout, mayRecover, let rule else { return }

    mayRecover = false
    recovery = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }

      do { try replace(with: rule) }
      catch {
        recoverAndStopTap("Could not restart the modifier remap keyboard tap")
      }
    }
  }
}
