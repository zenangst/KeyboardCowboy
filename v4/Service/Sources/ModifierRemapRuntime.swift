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
@Observable
final class ModifierRemapRuntime {
  private typealias Store = ModifierRemapping.DocumentStore
  struct Target: Equatable {
    let pid: pid_t
    enum Identity: Equatable {
      case launched(Date)
      case undated(NSRunningApplication)
    }

    let identity: Identity

    init(pid: pid_t, launchDate: Date) {
      self.pid = pid
      identity = .launched(launchDate)
    }

    init?(_ app: NSRunningApplication?) {
      guard let app, !app.isTerminated else { return nil }

      pid = app.processIdentifier
      guard pid > 0 else { return nil }

      identity = app.launchDate.map(Identity.launched) ?? .undated(app)
    }
  }

  private static let v3BundleIDs = ["com.zenangst.Keyboard-Cowboy", "com.zenangst.Keyboard-Cowboy.development"]
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ModifierRemapping")
  private let clock = ContinuousClock()
  private let epoch = ContinuousClock.now
  private let keyboard: KeyboardActivation
  @MainActor
  struct Host {
    var hasAccess = { CGPreflightListenEventAccess() && CGPreflightPostEventAccess() && AXIsProcessTrusted() }
    var secureInput = { IsSecureEventInputEnabled() }
    var sessionActive = {
      guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }

      return session[kCGSessionOnConsoleKey] as? Bool == true && session[kCGSessionLoginDoneKey] as? Bool == true
        && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    var keyHeld: (UInt16) -> Bool = { CGEventSource.keyState(.hidSystemState, key: $0) }
    var frontmost = { ModifierRemapRuntime.target(for: NSWorkspace.shared.frontmostApplication) }
    var notifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    var postSystem: (CGEvent, CGEventTapProxy?) -> Void = { event, proxy in
      if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cgSessionEventTap) }
    }
  }

  private let host: Host
  private let isV3Running: () -> Bool
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  private var input = ModifierRemapInput()
  private var delivery = ModifierRemapping.OutputDelivery()
  private var functionInput = SystemFunctionInput()
  private var functionTimer: Task<Void, Never>?
  private var functionTarget: Target?
  private var tabTarget: Target?
  private var tabArmedAt: UInt64 = 0
  private typealias TabOutcome = ServiceIPC.Status.Remapping.TabOutcome
  private var tabOutcome: TabOutcome?
  private var watch: Task<Void, Never>?
  private var watchedURL: URL?
  private var recovery: Task<Void, Never>?
  private var needsBindingRefresh = false
  var restoreKeyboardBindings: (() -> Void)?
  private var sleeping = false
  private var inactive = false
  private var timer: Task<Void, Never>?
  private var quitTimeout: Task<Void, Never>?
  private var quitReply: (() -> Void)?
  private var boundaries: [any NSObjectProtocol] = []
  private var runningApplications: NSKeyValueObservation?
  private var snapshot: Store.Snapshot?
  private var escapeSuspended = false
  private var reconcileAfterSecureInput = false

  private(set) var status = "Modifier remaps are off"
  private(set) var isDraining = false
  var isOptedIn: Bool { watch != nil }
  private(set) var workflowHoldStatus = "Tab hold is off"
  private(set) var isWorkflowHoldActive = false
  private(set) var isWorkflowHoldDraining = false
  private typealias TabReason = ServiceIPC.Status.Remapping.TabInactiveReason
  private var tabInactiveReason: TabReason = .notOptedIn

  func runtimeStatus(requested: Bool) -> ServiceIPC.Status.Remapping {
    Self.runtimeStatus(
      requested: requested,
      tapEnabled: keyboard.isRemappingTapEnabled,
      optedIn: isWorkflowHoldActive,
      draining: isWorkflowHoldDraining,
      inactiveReason: tabInactiveReason,
      tabLastOutcome: tabOutcome
    )
  }

  static func runtimeStatus(
    requested: Bool,
    tapEnabled: Bool,
    optedIn: Bool,
    draining: Bool,
    inactiveReason: ServiceIPC.Status.Remapping.TabInactiveReason,
    tabLastOutcome: ServiceIPC.Status.Remapping.TabOutcome? = nil
  ) -> ServiceIPC.Status
    .Remapping {
    let reason: TabReason? = if draining, tapEnabled { .draining }
    else if !requested { .remappingOff }
    else if !optedIn { inactiveReason }
    else if !tapEnabled { .tapUnavailable }
    else { nil }
    return .init(
      requested: requested,
      tapEnabled: tapEnabled,
      tabOptedIn: optedIn,
      tabInactiveReason: reason,
      tabLastOutcome: tabLastOutcome
    )
  }

  private var wantsTap: Bool { input.session.rule != nil || isWorkflowHoldActive }
  private var awaitsSuppressedRelease: Bool {
    input.session.awaitsSuppressedRelease || functionInput.awaitsRelease
  }

  init(
    keyboard: KeyboardActivation,
    host: Host = .init(),
    isV3Running: @escaping () -> Bool = { ModifierRemapRuntime.v3IsRunning }
  ) {
    self.keyboard = keyboard
    self.host = host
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
      escapeSuspended = false
      watch = try observe(url) { [weak self] in await self?.reload(from: url) }
      watchedURL = url
      status = "Reading the saved modifier remap…"
      observeBoundaries()
    } catch {
      status = "Could not watch the saved modifier remap"
      log.error("Could not observe modifier-remaps.json.")
    }
  }

  func disable(reason: String = "Modifier remaps are off") {
    stopObserving()
    let cleanedUp = clearEscapePressState()
    finishOrDrain()
    status = cleanedUp ? reason : "Press and release Left Control if it stays active"
  }

  func applyWorkflowHold(_ rule: ModifierRemapping.Document.WorkflowHold?) {
    let enabled = rule?.isEnabled == true
    if enabled == isWorkflowHoldActive, !enabled || functionInput.rule == rule { return }
    let needsBaseline = !isWorkflowHoldActive && !functionInput.awaitsRelease
    cancelTabHold("Workflow hold is off")
    guard enabled else { finishOrDrain(); return }

    if let blocked = activationBlocker {
      tabInactiveReason = blocked.reason
      workflowHoldStatus = blocked.message
      if blocked.reason == .secureInput { suspendForSecureInput() }
      return
    }
    functionInput.rule = rule
    do {
      if !keyboard.isRemappingTapEnabled { try startTap() }
      if needsBaseline { rebaseTab() }
      isWorkflowHoldActive = true
      tabOutcome = .noTabCallback
      workflowHoldStatus = "Workflow hold applies Fn to keyboard events"
      observeBoundaries()
    } catch {
      tabInactiveReason = .tapUnavailable
      workflowHoldStatus = "Could not enable Tab hold: \(error.localizedDescription)"
    }
  }

  private func disableTabHold(reason: String = "Tab hold is off", code: TabReason = .notOptedIn) {
    cancelTabHold(reason, code: code)
    finishOrDrain()
  }

  private func cancelTabHold(_ reason: String, code: TabReason = .notOptedIn) {
    keyboard.cancelDesktopDispatch()
    tabInactiveReason = code
    cancelFunctionHold()
    if code == .secureInput, let functionTarget { releaseFunctionPairs(from: functionTarget) }
    tabTarget = nil
    isWorkflowHoldActive = false
    tabOutcome = nil
    workflowHoldStatus = reason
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
    hasRunningV3 { id in
      NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
    }
  }

  static func hasRunningV3(_ isRunning: (String) -> Bool) -> Bool {
    v3BundleIDs.contains(where: isRunning)
  }

  private func observeBoundaries() {
    guard boundaries.isEmpty else { return }

    let names = [
      NSWorkspace.willSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.didWakeNotification,
      NSWorkspace.sessionDidBecomeActiveNotification
    ]
    boundaries = names.map { name in
      host.notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }

          RunDiagnostics.active?.record("session event=\(name.rawValue)")
          switch name {
          case NSWorkspace.didWakeNotification: self.sleeping = false; return
          case NSWorkspace.sessionDidBecomeActiveNotification: self.inactive = false; return
          case NSWorkspace.willSleepNotification: self.sleeping = true
          default: self.inactive = true
          }
          guard self.keyboard.isRemapping || self.isOptedIn && !self.escapeSuspended else { return }

          self.suspendForDiscontinuity("Modifier remaps stopped for sleep or session switch", code: .sessionChanged)
          self.scheduleRecovery()
        }
      }
    }
    boundaries.append(host.notifications.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.focusChanged(to: Self.target(for: app)) }
    })
    // App launch notifications omit LSUIElement apps such as v3.
    runningApplications = NSWorkspace.shared.observe(\.runningApplications, options: [
      .initial,
      .new
    ]) { [weak self] _, _ in
      Task { @MainActor in self?.checkForV3Launch() }
    }
  }

  func checkForV3Launch() {
    guard isV3Running() else { return }

    if isWorkflowHoldActive {
      disableTabHold(reason: "Tab hold turned off because Keyboard Cowboy v3 launched", code: .conflictingRuntime)
    }
    if isOptedIn {
      disable(reason: "Modifier remaps turned off because Keyboard Cowboy v3 launched")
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
    clearEscapePressState()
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
    recovery?.cancel()
    recovery = nil
    watchedURL = nil
    cancelTabHold("Tab hold is off")
    watch?.cancel()
    watch = nil
    snapshot = nil
  }

  private func removeBoundaryObservers() {
    sleeping = false
    inactive = false
    for observer in boundaries { host.notifications.removeObserver(observer) }
    boundaries = []
    runningApplications?.invalidate()
    runningApplications = nil
  }

  @concurrent private static func load(from url: URL) async throws -> Store.Snapshot {
    try Store.load(from: url)
  }

  var sessionReady: Bool { !sleeping && !inactive && host.sessionActive() }

  private func scheduleRecovery() {
    guard let url = watchedURL else { return }

    recovery?.cancel()
    escapeSuspended = true
    // Secure Input has no matching end notification. Retry only while temporarily paused.
    recovery = Task { [weak self] in
      while true {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        guard sessionReady, activationBlocker == nil else { continue }

        escapeSuspended = false
        snapshot = nil
        await reload(from: url)
        guard !Task.isCancelled, needsBindingRefresh, isOptedIn, let snapshot else { return }

        if !keyboard.isRemappingTapEnabled,
           snapshot.document.workflowHold?.isEnabled == true || ModifierRemapInput
             .supportedRule(in: snapshot.document) != nil {
          escapeSuspended = true
          continue
        }
        return
      }
    }
  }

  private func reload(from url: URL) async {
    let latest: Store.Snapshot
    do {
      latest = try await Self.load(from: url)
    } catch {
      guard !Task.isCancelled, !escapeSuspended else { return }

      snapshot = nil
      applyWorkflowHold(nil)
      do {
        try replace(with: nil)
        status = "Could not read the saved modifier remap"
      } catch { pauseAndDrain("Could not read the saved modifier remap") }
      return
    }
    guard !Task.isCancelled, !escapeSuspended, latest != snapshot else { return }
    guard sessionReady else {
      suspendForDiscontinuity("Remapping paused until session is active", code: .sessionChanged)
      scheduleRecovery()
      return
    }

    snapshot = latest
    applyWorkflowHold(latest.document.workflowHold)
    guard !escapeSuspended else { return }

    let rule = ModifierRemapInput.supportedRule(in: latest.document)
    do {
      try replace(with: rule)
      if rule == nil, latest.document.workflowHold?.isEnabled == true {
        status = workflowHoldStatus
      } else if rule == nil {
        status = latest.document.mapping?.isEnabled == true
          ? "Only Escape tap / Left Control hold is supported"
          : "Save an enabled Escape tap / Left Control hold remap in the editor"
      }
    } catch {
      pauseAndDrain("Could not apply the saved modifier remap")
    }
    if needsBindingRefresh, sessionReady, activationBlocker == nil,
       keyboard.isRemappingTapEnabled || (rule == nil && latest.document.workflowHold?.isEnabled != true) {
      needsBindingRefresh = false
      restoreKeyboardBindings?()
    }
  }

  func replace(with rule: ModifierRemapping.Rule?) throws {
    if input.session.rule != rule {
      keyboard.cancelPeek()
      timer?.cancel()
      timer = nil
      if delivery.needsRecovery, !recoverOutput() { throw ModifierRemapping.OutputDelivery.Failure.recoveryRequired }
      try send(input.session.updateRule(nil))
      if rule != nil {
        rebaseEscape(streamGap: !keyboard.isRemappingTapEnabled)
        _ = input.session.updateRule(rule)
      }
    }
    if rule != nil {
      if let blocked = activationBlocker {
        _ = input.session.updateRule(nil)
        status = blocked.message
        if blocked.reason == .secureInput { suspendForSecureInput(); return }
        finishOrDrain()
        return
      }
      if !keyboard.isRemappingTapEnabled { try startTap() }
      status = "Escape tap / Left Control hold is active"
    } else {
      finishOrDrain()
    }
  }

  private var activationBlocker: (reason: TabReason, message: String)? {
    if isV3Running() { return (.conflictingRuntime, "Quit Keyboard Cowboy v3, then disable and re-enable remapping") }
    if !host.hasAccess() {
      return (.permissions, "Remapping needs Input Monitoring and Accessibility")
    }
    if host.secureInput() { return (.secureInput, "Remapping paused by Secure Event Input") }
    return nil
  }

  private func startTap() throws {
    guard recoverOutput() else { throw ModifierRemapping.OutputDelivery.Failure.recoveryRequired }

    reconcileAfterSecureInput = false
    if keyboard.isRemapping { keyboard.stopRemapping() }
    try keyboard.startRemapping(
      remap: { [weak self] event in self?.receive(event) ?? true },
      forwardsContinuation: { [weak self] in self?.functionInput.forwardingContinuation == true },
      finishMatch: { [weak self] event, forwards in
        guard let self else { return forwards }

        do {
          return try functionInput.finishMatch(event, forwards: forwards, emit: functionEmitter)
        } catch {
          if event.keyCode == kVK_Escape { pauseAndDrain("Could not replay Escape") }
          else { disableTabHold(reason: "Could not replay the tap", code: .outputFailure) }
          return false
        }
      },
      ownedTabDown: { [weak self] in
        guard let self, isWorkflowHoldActive else { return }

        tabOutcome = .rejectedOwnership
      },
      invalidateHold: { [weak self] in
        guard let self else { return }

        cancelFunctionHold()
      }, onDisruption: { [weak self] reason in self?.disrupted(reason) },
    )
    if functionInput.awaitsRelease { rebaseTab() }
    log.info("Shared keyboard remapping tap installed.")
    RunDiagnostics.active?.record("remap tapInstalled")
  }

  private func receive(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    functionInput.beginEvent()
    if event.type.rawValue == NSEvent.EventType.systemDefined.rawValue,
       functionInput.rule == nil || !SystemFunctionInput.recognizesAuxiliary(event) { return true }
    if host.secureInput() {
      if wantsTap { suspendForSecureInput() }
    } else if reconcileAfterSecureInput {
      reconcileAfterSecureInput = false
      let arrivingUp = event.type == .keyUp ? UInt16(exactly: event.keyCode) : nil
      rebaseEscape(streamGap: true, retaining: arrivingUp)
      if functionInput.awaitsRelease { rebaseTab(retaining: arrivingUp) }
      updateDrainState()
    }
    let now = epoch.duration(to: clock.now)
    let poster = poster
    let functionForwards = routeFunction(event)
    var forwards = functionForwards ?? true
    if functionForwards == nil, event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged,
       input.session.rule != nil || isDraining || input.reconciledRelease {
      let decision = input.route(event, at: now, draining: isDraining, delivery: &delivery) {
        try Self.post($0, flags: $1, using: poster, proxy: event.proxy)
      }
      forwards = decision.forwards
      if decision.failed {
        status = clearEscapePressState()
          ? "Modifier remaps stopped after ambiguous input or output failure"
          : "Press and release Left Control if it stays active"
      }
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

  private func rebaseTab(retaining arrivingUp: UInt16? = nil) {
    tabArmedAt = DispatchTime.now().uptimeNanoseconds
    // Flags-changed edges cancel pending taps rather than entering the key-pair tracker.
    let modifiers = UInt16(kVK_RightCommand) ... UInt16(kVK_Function)
    let held = Set((UInt16(0) ... 255).filter {
      !modifiers.contains($0) && ($0 == arrivingUp || host.keyHeld($0))
    })
    functionInput.reconcile(held: held, nativeFn: host.keyHeld(UInt16(kVK_Function)))
  }

  private var functionEmitter: SystemFunctionInput.Emit {
    { [poster, host] code, type, flags, proxy in
      guard !host.secureInput() else { return }

      let edge = try poster.createEvent(keyCode: code, action: type == .keyUp ? .up : .down, flags: flags)
      edge.type = type
      host.postSystem(edge, proxy)
    }
  }

  /// A physical release can represent a complete tap. Offer its logical down
  /// to workflows first, then insert that down before the returned logical up.
  nonisolated static func finishTap(
    _ input: MachPortSystem.InterceptedEvent,
    forwards: Bool,
    emit: SystemFunctionInput.Emit
  ) throws {
    guard forwards, input.type == .keyUp, input.event.type == .keyDown,
          let key = UInt16(exactly: input.logicalKeyCode) else { return }

    try emit(key, .keyDown, input.event.flags, input.proxy)
    input.event.type = .keyUp
  }

  private func cancelFunctionHold(emitRelease: Bool = true) {
    functionTimer?.cancel()
    functionTimer = nil
    do { try functionInput.cancel(emit: emitRelease ? functionEmitter : { _, _, _, _ in }) }
    catch { workflowHoldStatus = "Could not release the logical Fn key" }
  }

  private func routeFunction(_ event: MachPortSystem.InterceptedEvent) -> Bool? {
    guard functionInput.rule != nil, isWorkflowHoldActive || functionInput.awaitsRelease else { return nil }

    let isSource = event.keyCode == kVK_Tab && (event.type == .keyDown || event.type == .keyUp)
    let target = (isSource || functionInput.active) ? Self.tabEventTarget(
      frontmost: host.frontmost(), eventPID: event.event.getIntegerValueField(.eventTargetUnixProcessID),
    ) : nil
    if target != tabTarget { followFunctionFocus(to: target) }
    // A consumed digit's physical up can still carry the previous Space's target.
    let currentTarget = target != nil && (tabTarget == nil || target == tabTarget) && event.event
      .timestamp >= tabArmedAt
    let eligible = (currentTarget || functionInput.drainsConsumedPair(event)) && isWorkflowHoldActive
      && activationBlocker == nil && !input.logicalControl
      && input.session.holdDeadline == nil
    let sourceKnown = isSource || !functionInput.active || host.keyHeld(UInt16(kVK_Tab))
    if functionInput.active, !eligible || !sourceKnown {
      keyboard.cancelDesktopDispatch()
      cancelFunctionHold(emitRelease: sourceKnown)
    }
    if let previous = functionTarget, host.frontmost() != previous { releaseFunctionPairs(from: previous) }
    do {
      let emitter = functionEmitter
      let result = try functionInput.route(event, eligible: eligible, emit: emitter)
      if isSource, event.type == .keyDown, !event.isRepeat, functionInput.active, tabTarget == nil {
        tabTarget = target
        functionTarget = target
        tabOutcome = .claimed
      }
      if isSource, event.type == .keyUp { tabTarget = nil }
      if !functionInput.awaitsRelease { functionTarget = nil }
      if let deadline = functionInput.deadline, functionTimer == nil {
        functionTimer = Task { [weak self] in
          let now = DispatchTime.now().uptimeNanoseconds
          if deadline > now {
            do { try await Task.sleep(nanoseconds: deadline - now) } catch { return }
          }
          guard let self, !Task.isCancelled else { return }

          functionTimer = nil
          guard keyboard.isRemappingTapEnabled, activationBlocker == nil, host.frontmost() == tabTarget,
                host.keyHeld(UInt16(kVK_Tab))
          else {
            cancelFunctionHold(emitRelease: host.keyHeld(UInt16(kVK_Tab)))
            return
          }

          do { try functionInput.advance(at: deadline, emit: emitter) }
          catch { disableTabHold(reason: "Could not deliver Fn", code: .outputFailure) }
        }
      } else if functionInput.deadline == nil {
        functionTimer?.cancel()
        functionTimer = nil
      }
      return result
    } catch {
      disableTabHold(reason: "Could not deliver Tab / Fn output", code: .outputFailure)
      return isSource ? false : nil
    }
  }

  nonisolated static func tabEventTarget(
    frontmost: Target?, eventPID: Int64,
  ) -> Target? {
    guard let frontmost, frontmost.pid > 0, eventPID == 0 || eventPID == Int64(frontmost.pid) else { return nil }

    return frontmost
  }

  private func focusChanged(to target: Target?) {
    if target != host.frontmost(), functionInput.active, functionInput.canFollowFocus, isWorkflowHoldActive,
       keyboard.isRemappingTapEnabled, activationBlocker == nil, !host.secureInput(),
       !input.logicalControl, input.session.holdDeadline == nil, host.keyHeld(UInt16(kVK_Tab)) {
      return
    }

    tabArmedAt = DispatchTime.now().uptimeNanoseconds
    if tabTarget != target { followFunctionFocus(to: target) }
    if tabTarget != target {
      if functionInput.active { keyboard.cancelDesktopDispatch() }
      cancelFunctionHold(emitRelease: host.keyHeld(UInt16(kVK_Tab)))
    }
    if let previous = functionTarget, previous != target { releaseFunctionPairs(from: previous) }
    if wantsTap, host.secureInput() {
      suspendForSecureInput()
      return
    }
  }

  private func followFunctionFocus(to target: Target?) {
    guard let target, functionInput.canFollowFocus, isWorkflowHoldActive,
          keyboard.isRemappingTapEnabled, activationBlocker == nil,
          host.frontmost() == target, host.keyHeld(UInt16(kVK_Tab)) else { return }

    tabTarget = target
    functionTarget = target
  }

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

  private enum PostFailure: Error { case targetUnavailable, permissionLost, secureInput }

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
      guard keyboard.isRemappingTapEnabled else {
        suspendForDiscontinuity("Modifier remaps stopped because keyboard input is unavailable", code: .tapUnavailable)
        return
      }

      if IsSecureEventInputEnabled() {
        suspendForSecureInput()
        return
      }

      do { try send(input.session.advance(to: epoch.duration(to: clock.now))) }
      catch {
        pauseAndDrain("Modifier remaps stopped after hold output failed")
      }
    }
  }

  private func send(_ events: [ModifierRemapping.Event]) throws {
    try delivery.send(events, using: submit)
  }

  private func submit(_ event: ModifierRemapping.Event) throws {
    let poster = poster
    try input.submit(event) { try Self.post($0, flags: $1, using: poster) }
  }

  private static func post(
    _ event: ModifierRemapping.Event, flags: CGEventFlags, using poster: MachPortSystem.KeyboardEventPoster,
    proxy: CGEventTapProxy? = nil,
  ) throws {
    if event.phase != .up, IsSecureEventInputEnabled() { throw PostFailure.secureInput }
    guard CGPreflightPostEventAccess() else { throw PostFailure.permissionLost }

    let edge = try poster.createEvent(keyCode: event.keyCode, action: event.phase == .up ? .up : .down, flags: flags)
    if let proxy { edge.tapPostEvent(proxy) } else { edge.post(tap: .cgSessionEventTap) }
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

  private func rebaseEscape(streamGap: Bool, retaining arrivingUp: UInt16? = nil) {
    let held = Set([ModifierRemapInput.source, ModifierRemapInput.control.keyCode].filter {
      $0 == arrivingUp || CGEventSource.keyState(.hidSystemState, key: $0)
    })
    input.arm(
      held: held,
      flags: CGEventSource.flagsState(.hidSystemState),
      at: DispatchTime.now().uptimeNanoseconds,
      streamGap: streamGap
    )
  }

  @discardableResult
  private func clearEscapePressState() -> Bool {
    timer?.cancel()
    timer = nil
    refreshPhysicalState()
    _ = input.session.updateRule(nil)
    return recoverOutput()
  }

  private func finishOrDrain() {
    updateDrainState()
    if !wantsTap, !isDraining, !isWorkflowHoldDraining { stopTap() }
  }

  private func updateDrainState() {
    let hasTap = keyboard.isRemappingTapEnabled
    isDraining = hasTap && input.session.rule == nil && input.session.awaitsSuppressedRelease
    isWorkflowHoldDraining = hasTap && !isWorkflowHoldActive && functionInput.awaitsRelease
  }

  private func stopTap() {
    do { try functionInput.releasePairs(emit: functionEmitter) }
    catch { workflowHoldStatus = "Could not release a translated key" }
    isDraining = false
    isWorkflowHoldDraining = false
    keyboard.stopRemapping()
    if !isOptedIn, !isWorkflowHoldActive { removeBoundaryObservers() }
  }

  private func releaseFunctionPairs(from target: Target) {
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

  private func recoverAndStopTap(_ message: String? = nil, code: TabReason = .notOptedIn) {
    if let message, isWorkflowHoldActive { cancelTabHold(message, code: code) }
    let cleanedUp = clearEscapePressState()
    stopTap()
    if let message {
      status = cleanedUp ? message : "Press and release Left Control if it stays active"
      log.info("\(message, privacy: .public)")
    }
  }

  private func pauseAndDrain(_ message: String, code: TabReason = .outputFailure) {
    if isWorkflowHoldActive { cancelTabHold(message, code: code) }
    status = clearEscapePressState() ? message : "Press and release Left Control if it stays active"
    finishOrDrain()
    log.info("\(message, privacy: .public)")
  }

  private func suspendForSecureInput() {
    keyboard.invalidateQueuedDispatch()
    reconcileAfterSecureInput = true
    escapeSuspended = isOptedIn
    pauseAndDrain("Remapping paused by Secure Event Input", code: .secureInput)
    scheduleRecovery()
  }

  private func suspendForDiscontinuity(_ message: String, code: TabReason) {
    keyboard.invalidateQueuedDispatch()
    escapeSuspended = isOptedIn
    recoverAndStopTap(message, code: code)
  }

  private func disrupted(_ reason: MachPortSystem.EventTap.Disruption) {
    functionInput = .init()
    if quitReply != nil {
      Task { [weak self] in self?.finishQuit() }
    } else {
      needsBindingRefresh = true
      log.info("Modifier remap tap interrupted: \(String(describing: reason), privacy: .public)")
      RunDiagnostics.active?.record("remap interrupted")
      suspendForDiscontinuity("Remapping interrupted; waiting to reconnect", code: .interrupted)
      scheduleRecovery()
    }
  }
}
