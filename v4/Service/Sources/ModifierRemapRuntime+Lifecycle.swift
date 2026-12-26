import AppKit
import ApplicationServices
import Carbon
import Darwin
import FileSystem
import MachPortSystem
import ModifierRemappingFeature
import Observation
import OSLog
import ServiceIPC

@MainActor
extension ModifierRemapRuntime {
  static func target(for app: NSRunningApplication?) -> Target? {
    Target(app)
  }

  static func matchesTarget(_ target: Target, application: NSRunningApplication?) throws -> Bool {
    guard let application, !application.isTerminated, application.processIdentifier == target.pid else { return false }

    switch target.identity {
    case let .undated(original):
      return !original.isTerminated && original == application
    case let .launched(date):
      guard let current = application.launchDate else { throw PostFailure.targetUnavailable }

      return current == date
    }
  }

  enum PostFailure: Error { case targetUnavailable, permissionLost, secureInput }

  func scheduleHold() {
    guard let deadline = input.session.holdDeadline else {
      timer?.cancel()
      timer = nil
      return
    }
    guard timer == nil else { return }

    timer = Task { [weak self, clock, epoch] in
      do { try await clock.sleep(until: epoch.advanced(by: deadline)) } catch { return }
      guard let self, !Task.isCancelled else { return }

      timer = nil
      guard keyboard.isRemappingTapEnabled else {
        suspendForDiscontinuity("Modifier remaps stopped because keyboard input is unavailable", code: .tapUnavailable)
        return
      }

      if IsSecureEventInputEnabled() {
        suspendForSecureInput()
        return
      }

      do { try send(input.session.advance(to: epoch.duration(to: clock.now))) } catch {
        pauseAndDrain("Modifier remaps stopped after hold output failed")
      }
    }
  }

  func installDualRoleRules(_ rules: [ModifierRemapping.Rule], typingProtectionEnabled: Bool = false) throws {
    if multiInput.session.rules != rules { cancelIdleLetter() }
    let cleanup = multiInput.install(rules, typingProtectionEnabled: typingProtectionEnabled)
    if !cleanup.isEmpty { try sendMulti(cleanup) }
    multiTimer?.cancel()
    multiTimer = nil
    if multiInput.isActive, !keyboard.isRemappingTapEnabled {
      guard let blocked = activationBlocker else {
        try startTap()
        scheduleMultiHold()
        return
      }

      status = blocked.message
      if blocked.reason == .secureInput { suspendForSecureInput() }
      return
    }
    scheduleMultiHold()
    finishOrDrain()
  }

  func scheduleMultiHold() {
    let deferredSource = idleLetterPress?.rule.source.keyCode
    guard let deadline = multiInput.holdDeadlines.filter({ $0.key != deferredSource }).values.min() else {
      multiTimer?.cancel()
      multiTimer = nil
      return
    }

    multiTimer?.cancel()

    multiTimer = Task { [weak self, clock, epoch] in
      do { try await clock.sleep(until: epoch.advanced(by: deadline)) } catch { return }
      guard let self, !Task.isCancelled else { return }

      multiTimer = nil
      guard keyboard.isRemappingTapEnabled else {
        suspendForDiscontinuity("Modifier remaps stopped because keyboard input is unavailable", code: .tapUnavailable)
        return
      }

      if host.secureInput() {
        suspendForSecureInput()
        return
      }
      do {
        try sendMulti(multiInput.advance(to: epoch.duration(to: clock.now)))
      } catch {
        pauseAndDrain("Modifier remaps stopped after dual-role hold output failed")
      }
      scheduleMultiHold()
    }
  }

  func sendMulti(_ events: [ModifierRemapping.Event], proxy: CGEventTapProxy? = nil) throws {
    let poster = poster
    try multiInput.send(events, protected: protectedMultiModifiers) { event, flags in
      if event.keyCode == UInt16(kVK_Function) {
        if event.phase != .up, host.secureInput() { throw PostFailure.secureInput }
        guard CGPreflightPostEventAccess() else { throw PostFailure.permissionLost }

        let edge = try poster.createEvent(
          keyCode: event.keyCode, action: event.phase == .up ? .up : .down, flags: flags,
        )
        edge.type = .flagsChanged
        if let proxy { edge.tapPostEvent(proxy) } else { host.postSystem(edge, nil) }
      } else {
        try Self.post(
          event, flags: flags, using: poster, proxy: proxy, secureInput: host.secureInput, post: host.postSystem,
        )
      }
    }
  }

  var protectedMultiModifiers: Set<UInt16> {
    var protected: Set<UInt16> = []
    if input.logicalControl { protected.insert(ModifierRemapInput.control.keyCode) }
    if functionInput.active { protected.insert(UInt16(kVK_Function)) }
    return protected
  }

  func send(_ events: [ModifierRemapping.Event]) throws {
    try delivery.send(events, using: submit)
  }

  func submit(_ event: ModifierRemapping.Event) throws {
    let poster = poster
    try input.submit(event) {
      try Self.post($0, flags: $1, using: poster, secureInput: host.secureInput, post: host.postSystem)
    }
  }

  static func post(
    _ event: ModifierRemapping.Event, flags: CGEventFlags, using poster: MachPortSystem.KeyboardEventPoster,
    proxy: CGEventTapProxy? = nil,
    secureInput: () -> Bool = { IsSecureEventInputEnabled() },
    post: (CGEvent, CGEventTapProxy?) -> Void = { event, _ in event.post(tap: .cgSessionEventTap) },
  ) throws {
    if event.phase != .up, secureInput() { throw PostFailure.secureInput }
    guard CGPreflightPostEventAccess() else { throw PostFailure.permissionLost }

    let edge = try poster.createEvent(keyCode: event.keyCode, action: event.phase == .up ? .up : .down, flags: flags)
    if let proxy { edge.tapPostEvent(proxy) } else { post(edge, nil) }
  }

  func recoverOutput() -> Bool {
    do {
      try delivery.recover(using: submit)
      return true
    } catch {
      log.error("Could not submit modifier cleanup. Press and release physical Left Control if it stays active.")
      return false
    }
  }

  func refreshPhysicalState() {
    let held = Set([ModifierRemapInput.source, ModifierRemapInput.control.keyCode].filter {
      CGEventSource.keyState(.hidSystemState, key: $0)
    })
    input.reset(held: held, flags: CGEventSource.flagsState(.hidSystemState))
  }

  func rebaseEscape(streamGap: Bool, retaining arrivingUp: UInt16? = nil) {
    let held = Set([ModifierRemapInput.source, ModifierRemapInput.control.keyCode].filter {
      $0 == arrivingUp || CGEventSource.keyState(.hidSystemState, key: $0)
    })
    input.arm(
      held: held,
      flags: CGEventSource.flagsState(.hidSystemState),
      at: DispatchTime.now().uptimeNanoseconds,
      streamGap: streamGap,
    )
  }

  @discardableResult
  func clearEscapePressState() -> Bool {
    idleLetterPress = nil
    timer?.cancel()
    timer = nil
    multiTimer?.cancel()
    multiTimer = nil
    refreshPhysicalState()
    multiInput.refreshPhysicalFlags(CGEventSource.flagsState(.hidSystemState))
    _ = input.session.updateRule(nil)
    _ = multiInput.reset()
    do {
      try multiInput.recover(protected: protectedMultiModifiers) { event, flags in
        try Self.post(event, flags: flags, using: poster)
      }
    } catch {
      return false
    }
    return recoverOutput()
  }

  func finishOrDrain() {
    updateDrainState()
    if !wantsTap, !isDraining, !isWorkflowHoldDraining { stopTap() }
  }

  func updateDrainState() {
    let hasTap = keyboard.isRemappingTapEnabled
    isDraining = hasTap && (
      input.session.rule == nil && input.session.awaitsSuppressedRelease
        || !multiInput.isActive && multiInput.awaitsSuppressedRelease
    )
    isWorkflowHoldDraining = hasTap && !isWorkflowHoldActive && functionInput.awaitsRelease
  }

  func stopTap() {
    cancelIdleLetter()
    multiInput.cancelTypingStreak()
    multiTimer?.cancel()
    multiTimer = nil
    do {
      try functionInput.releasePairs(emit: functionEmitter)
    } catch {
      workflowHoldStatus = "Could not release a translated key"
    }
    isDraining = false
    isWorkflowHoldDraining = false
    keyboard.stopRemapping()
    if !isOptedIn, !isWorkflowHoldActive { removeBoundaryObservers() }
  }

  func releaseFunctionPairs(from target: Target) {
    do {
      try functionInput.releasePairs(includeUntranslated: true) { code, _, flags, _ in
        guard !host.secureInput() else { return }

        let app = NSRunningApplication(processIdentifier: target.pid)
        if app == nil, kill(target.pid, 0) == 0 || errno != ESRCH { throw PostFailure.targetUnavailable }
        guard try Self.matchesTarget(target, application: app) else { return }
        guard CGPreflightPostEventAccess() else { throw PostFailure.permissionLost }

        try poster.createEvent(keyCode: code, action: .up, flags: flags).postToPid(target.pid)
      }
      functionTarget = nil
    } catch {
      workflowHoldStatus = "Could not release a translated key in the previous application"
    }
  }

  func recoverAndStopTap(_ message: String? = nil, code: TabReason = .notOptedIn) {
    if let message, isWorkflowHoldActive { cancelTabHold(message, code: code) }
    let cleanedUp = clearEscapePressState()
    stopTap()
    if let message {
      status = cleanedUp ? message : "Press and release Left Control if it stays active"
      log.info("\(message, privacy: .public)")
    }
  }

  func pauseAndDrain(_ message: String, code: TabReason = .outputFailure) {
    if isWorkflowHoldActive { cancelTabHold(message, code: code) }
    status = clearEscapePressState() ? message : "Press and release Left Control if it stays active"
    finishOrDrain()
    log.info("\(message, privacy: .public)")
  }

  func suspendForSecureInput() {
    keyboard.invalidateQueuedDispatch()
    reconcileAfterSecureInput = true
    escapeSuspended = isOptedIn
    pauseAndDrain("Remapping paused by Secure Event Input", code: .secureInput)
    scheduleRecovery()
  }

  func suspendForDiscontinuity(_ message: String, code: TabReason) {
    keyboard.invalidateQueuedDispatch()
    escapeSuspended = isOptedIn
    recoverAndStopTap(message, code: code)
  }

  func disrupted(_ reason: MachPortSystem.EventTap.Disruption) {
    functionInput = .init()
    if quitReply != nil {
      Task { [weak self] in self?.finishQuit() }
    } else {
      needsBindingRefresh = true
      log.info("Modifier remap tap interrupted: \(String(describing: reason), privacy: .public)")
      RunDiagnostics.active?.record("remap interrupted reason=\(reason)")
      suspendForDiscontinuity("Remapping interrupted; waiting to reconnect", code: .interrupted)
      scheduleRecovery()
    }
  }
}
