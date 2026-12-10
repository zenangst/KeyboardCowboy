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
  private typealias LayerStore = ModifierRemapping.LayerDocumentStore
  private static let v3BundleIDs = ["com.zenangst.Keyboard-Cowboy", "com.zenangst.Keyboard-Cowboy.development"]
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ModifierRemapping")
  private let clock = ContinuousClock()
  private let epoch = ContinuousClock.now
  private let keyboard: KeyboardActivation
  @MainActor
  struct TabHost {
    var hasAccess = { CGPreflightListenEventAccess() && CGPreflightPostEventAccess() }
    var secureInput = { IsSecureEventInputEnabled() }
    var keyHeld: (UInt16) -> Bool = { CGEventSource.keyState(.hidSystemState, key: $0) }
    var frontmost = { ModifierRemapRuntime.target(for: NSWorkspace.shared.frontmostApplication) }
    var notifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    var loadWorkflowHold: () throws -> ModifierRemapping.Document.WorkflowHold? = {
      try ModifierRemapping.DocumentStore.load(from: ModifierRemapping.DocumentStore.defaultURL()).document.workflowHold
    }

    var postSystem: (CGEvent, CGEventTapProxy?) -> Void = { event, proxy in
      if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cgSessionEventTap) }
    }

    var preflight: @MainActor () throws -> Void = TabHoldActions.preflight
    var post: (CGEvent, pid_t) -> Void = { $0.postToPid($1) }
    var enqueue: (@escaping @MainActor () async -> Void) -> Void = { work in Task { await work() } }
    var openSpotlight: @MainActor () throws -> Void = TabHoldActions.openSpotlight
    var openRex: @MainActor () async throws -> Void = TabHoldActions.openRex
  }

  private let tabHost: TabHost
  private let isV3Running: () -> Bool
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  private var input = ModifierRemapInput()
  private var delivery = ModifierRemapping.OutputDelivery()
  private var layerInput = MomentaryLayerInput()
  private var tabInput = TabHoldInput()
  private var functionInput = SystemFunctionInput()
  private var functionTimer: Task<Void, Never>?
  private var functionTarget: MomentaryLayerInput.Target?
  private var tabTarget: MomentaryLayerInput.Target?
  private var tabArmedAt: UInt64 = 0
  private var tabGeneration = 0
  private typealias TabOutcome = ServiceIPC.Status.Remapping.TabOutcome
  private var tabOutcome: TabOutcome?
  // An older launch completion must not overwrite a newer Tab attempt.
  private var tabAttempt = 0
  private nonisolated static let tabModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn, .maskAlphaShift]
  private var watch: Task<Void, Never>?
  private var layerWatch: Task<Void, Never>?
  private var layerSnapshot: LayerStore.Snapshot?
  private var timer: Task<Void, Never>?
  private var quitTimeout: Task<Void, Never>?
  private var quitReply: (() -> Void)?
  private var boundaries: [any NSObjectProtocol] = []
  private var runningApplications: NSKeyValueObservation?
  private var snapshot: Store.Snapshot?
  private var escapeSuspended = false
  private var layerSuspended = false
  private var reconcileAfterSecureInput = false

  private(set) var status = "Modifier remaps are off"
  private(set) var isDraining = false
  var isOptedIn: Bool { watch != nil }
  private(set) var layerStatus = "Momentary layer is off"
  private(set) var isLayerDraining = false
  var isLayerOptedIn: Bool { layerWatch != nil }
  private(set) var tabPresetStatus = "Tab hold is off"
  private(set) var isTabPresetOptedIn = false
  private(set) var isTabPresetDraining = false
  private typealias TabReason = ServiceIPC.Status.Remapping.TabInactiveReason
  private var tabInactiveReason: TabReason = .notOptedIn

  func runtimeStatus(requested: Bool) -> ServiceIPC.Status.Remapping {
    Self.runtimeStatus(requested: requested, tapEnabled: keyboard.isRemappingTapEnabled, optedIn: isTabPresetOptedIn,
                       draining: isTabPresetDraining, inactiveReason: tabInactiveReason, tabLastOutcome: tabOutcome)
  }

  static func runtimeStatus(requested: Bool, tapEnabled: Bool, optedIn: Bool, draining: Bool,
                            inactiveReason: ServiceIPC.Status.Remapping.TabInactiveReason,
                            tabLastOutcome: ServiceIPC.Status.Remapping.TabOutcome? = nil) -> ServiceIPC.Status.Remapping
  {
    let reason: TabReason? = if draining, tapEnabled { .draining }
    else if !requested { .remappingOff }
    else if !optedIn { inactiveReason }
    else if !tapEnabled { .tapUnavailable }
    else { nil }
    return .init(requested: requested, tapEnabled: tapEnabled, tabOptedIn: optedIn, tabInactiveReason: reason,
                 tabLastOutcome: tabLastOutcome)
  }

  private var wantsTap: Bool { input.session.rule != nil || layerInput.layer != nil || isTabPresetOptedIn }
  private var awaitsSuppressedRelease: Bool {
    input.session.awaitsSuppressedRelease || layerInput.awaitsSuppressedRelease || tabInput.awaitsSuppressedRelease || functionInput.awaitsRelease
  }

  init(keyboard: KeyboardActivation, tabHost: TabHost = .init(),
       isV3Running: @escaping () -> Bool = { ModifierRemapRuntime.v3IsRunning })
  {
    self.keyboard = keyboard
    self.tabHost = tabHost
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
      layerSuspended = false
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

  func setTabPresetOptIn(_ enabled: Bool) {
    guard enabled != isTabPresetOptedIn else {
      if !enabled { tabInactiveReason = .notOptedIn }
      return
    }
    guard enabled else {
      disableTabHold()
      return
    }
    guard !isTabPresetDraining else { return }

    if let blocked = activationBlocker {
      tabInactiveReason = blocked.reason
      tabPresetStatus = blocked.message
      return
    }
    do {
      let rule = try tabHost.loadWorkflowHold()
      functionInput.rule = rule?.isEnabled == true ? rule : nil
      if functionInput.rule == nil { try tabHost.preflight() }
    } catch {
      tabInactiveReason = .prerequisiteUnavailable
      tabPresetStatus = "Could not enable Tab hold: \(error.localizedDescription)"
      return
    }
    do {
      if !keyboard.isRemappingTapEnabled { try startTap() }
      rebaseTab()
      isTabPresetOptedIn = true
      tabOutcome = .noTabCallback
      tabPresetStatus = functionInput.rule == nil ? "Tab+D/E preset is active" : "Tab hold applies Fn to keyboard events"
      observeBoundaries()
    } catch {
      tabInactiveReason = .tapUnavailable
      tabPresetStatus = "Could not enable Tab hold: \(error.localizedDescription)"
    }
  }

  private func disableTabHold(reason: String = "Tab hold is off", code: TabReason = .notOptedIn) {
    cancelTabHold(reason, code: code)
    finishOrDrain()
  }

  private func cancelTabHold(_ reason: String, code: TabReason = .notOptedIn) {
    tabInactiveReason = code
    tabGeneration += 1
    cancelFunctionHold()
    if code == .secureInput, let functionTarget { releaseFunctionPairs(from: functionTarget) }
    tabInput.cancel()
    tabTarget = nil
    isTabPresetOptedIn = false
    tabAttempt += 1
    tabOutcome = nil
    tabPresetStatus = reason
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

    let names = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
    boundaries = names.map { name in
      tabHost.notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.keyboard.isRemapping else { return }

          self.suspendForDiscontinuity("Modifier remaps stopped for sleep or session switch", code: .sessionChanged)
        }
      }
    }
    boundaries.append(tabHost.notifications.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.layerFocusChanged(to: Self.target(for: app)) }
    })
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      boundaries.append(tabHost.notifications.addObserver(
        forName: name, object: nil, queue: .main,
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.retryLayerCleanup() }
      })
    }
    // App launch notifications omit LSUIElement apps such as v3.
    runningApplications = NSWorkspace.shared.observe(\.runningApplications, options: [.initial, .new]) { [weak self] _, _ in
      Task { @MainActor in self?.checkForV3Launch() }
    }
  }

  func checkForV3Launch() {
    guard isV3Running() else { return }

    if isTabPresetOptedIn {
      disableTabHold(reason: "Tab hold turned off because Keyboard Cowboy v3 launched", code: .conflictingRuntime)
    }
    if isLayerOptedIn {
      disableLayer(reason: "Momentary layer turned off because Keyboard Cowboy v3 launched")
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
    retryLayerCleanup()
    stopTap()
    reply()
  }

  private func stopObserving() {
    cancelTabHold("Tab hold is off")
    watch?.cancel()
    watch = nil
    snapshot = nil
    layerWatch?.cancel()
    layerWatch = nil
    layerSnapshot = nil
  }

  private func removeBoundaryObservers() {
    for observer in boundaries { tabHost.notifications.removeObserver(observer) }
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
      guard !Task.isCancelled, !layerSuspended, latest != layerSnapshot else { return }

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
        layerStatus = blocked.message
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
      guard !Task.isCancelled, !layerSuspended else { return }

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
      guard !Task.isCancelled, !escapeSuspended else { return }

      snapshot = nil
      do {
        try replace(with: nil)
        status = "Could not read the saved modifier remap"
      } catch { pauseAndDrain("Could not read the saved modifier remap") }
      return
    }
    guard !Task.isCancelled, !escapeSuspended, latest != snapshot else { return }

    snapshot = latest
    let rule = ModifierRemapInput.supportedRule(in: latest.document)
    do {
      try replace(with: rule)
      if rule == nil {
        status = latest.document.mapping?.isEnabled == true
          ? "Only Escape tap / Left Control hold is supported"
          : "Save an enabled Escape tap / Left Control hold remap in the editor"
      }
    } catch {
      pauseAndDrain("Could not apply the saved modifier remap")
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
    if !tabHost.hasAccess() {
      return (.permissions, "Remapping needs Input Monitoring and Accessibility")
    }
    if tabHost.secureInput() { return (.secureInput, "Remapping paused by Secure Event Input") }
    return nil
  }

  private func startTap() throws {
    guard recoverOutput() else { throw ModifierRemapping.OutputDelivery.Failure.recoveryRequired }

    reconcileAfterSecureInput = false
    if keyboard.isRemapping { keyboard.stopRemapping() }
    try keyboard.startRemapping(
      remap: { [weak self] event in self?.receive(event) ?? true },
      forwardsContinuation: { [weak self] in self?.functionInput.forwardingContinuation == true },
      finishMatch: { [weak self] event, forwards, matched in
        guard let self else { return forwards }

        do {
          let (pass, fallback) = try functionInput.finishMatch(event, forwards: forwards, matched: matched, emit: functionEmitter)
          if let fallback, let tabTarget { performTabEffect(fallback, target: tabTarget) }
          return pass
        } catch {
          if event.keyCode == kVK_Escape { pauseAndDrain("Could not replay Escape") }
          else { disableTabHold(reason: "Could not replay the tap", code: .outputFailure) }
          return false
        }
      },
      ownedTabDown: { [weak self] in
        guard let self, isTabPresetOptedIn else { return }

        tabAttempt += 1
        tabOutcome = .rejectedOwnership
      },
      onDisruption: { [weak self] reason in self?.disrupted(reason) },
    )
    if tabInput.awaitsSuppressedRelease || functionInput.awaitsRelease { rebaseTab() }
    log.info("Shared keyboard remapping tap installed.")
  }

  private func receive(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    functionInput.beginEvent()
    if event.type.rawValue == NSEvent.EventType.systemDefined.rawValue,
       functionInput.rule == nil || !SystemFunctionInput.recognizesAuxiliary(event) { return true }
    if tabHost.secureInput() {
      if wantsTap { suspendForSecureInput() }
    } else if reconcileAfterSecureInput {
      reconcileAfterSecureInput = false
      let arrivingUp = event.type == .keyUp ? UInt16(exactly: event.keyCode) : nil
      rebaseEscape(streamGap: true, retaining: arrivingUp)
      rebaseLayer(streamGap: true, retaining: arrivingUp)
      if tabInput.awaitsSuppressedRelease || functionInput.awaitsRelease { rebaseTab(retaining: arrivingUp) }
      updateDrainState()
    }
    let now = epoch.duration(to: clock.now)
    let poster = poster
    let pendingLayerCleanup = layerInput.hasPendingCleanup
    let functionForwards = routeFunction(event)
    let tabForwards = functionForwards ?? (functionInput.rule != nil || routeTab(event))
    let keyboardEdge = event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged
    let runRemainingRemaps = functionForwards == nil && tabForwards && keyboardEdge
    let decision = runRemainingRemaps ? Self.route(
      event, at: now, escape: &input, escapeDelivery: &delivery, drainingEscape: isDraining,
      layer: &layerInput, frontmost: { Self.target(for: NSWorkspace.shared.frontmostApplication) },
      postEscape: { try Self.post($0, flags: $1, using: poster, proxy: event.proxy) }, postLayer: layerPoster,
    ) : (forwards: tabForwards, failed: false, escapeFailed: false)
    if decision.escapeFailed {
      if isLayerOptedIn { layerStatus = "Momentary layer stopped after Escape output failed" }
      status = clearEscapePressState()
        ? "Modifier remaps stopped after ambiguous input or output failure"
        : "Press and release Left Control if it stays active"
    }
    if decision.failed { layerStatus = "Momentary layer stopped after contested input or output failure" }
    if pendingLayerCleanup, !layerInput.hasPendingCleanup {
      layerStatus = "Momentary layer is off; keypad cleanup completed"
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
    return decision.forwards
  }

  private func rebaseTab(retaining arrivingUp: UInt16? = nil) {
    tabArmedAt = DispatchTime.now().uptimeNanoseconds
    // Flags-changed edges cancel pending taps rather than entering the key-pair tracker.
    let modifiers = UInt16(kVK_RightCommand) ... UInt16(kVK_Function)
    let held = Set((UInt16(0) ... 255).filter {
      !modifiers.contains($0) && ($0 == arrivingUp || tabHost.keyHeld($0))
    })
    tabInput.reconcile(physicallyHeldKeys: held)
    functionInput.reconcile(held: held, nativeFn: tabHost.keyHeld(UInt16(kVK_Function)))
  }

  private var functionEmitter: SystemFunctionInput.Emit {
    { [poster, tabHost] code, type, flags, proxy in
      let edge = try poster.createEvent(keyCode: code, action: type == .keyUp ? .up : .down, flags: flags)
      edge.type = type
      tabHost.postSystem(edge, proxy)
    }
  }

  /// A physical release can represent a complete tap. Offer its logical down
  /// to workflows first, then insert that down before the returned logical up.
  nonisolated static func finishTap(_ input: MachPortSystem.InterceptedEvent, forwards: Bool,
                                    emit: SystemFunctionInput.Emit) throws
  {
    guard forwards, input.type == .keyUp, input.event.type == .keyDown,
          let key = UInt16(exactly: input.logicalKeyCode) else { return }

    try emit(key, .keyDown, input.event.flags, input.proxy)
    input.event.type = .keyUp
  }

  private func cancelFunctionHold() {
    functionTimer?.cancel()
    functionTimer = nil
    do { try functionInput.cancel(emit: functionEmitter) }
    catch { tabPresetStatus = "Could not release the logical Fn key" }
  }

  private func routeFunction(_ event: MachPortSystem.InterceptedEvent) -> Bool? {
    guard functionInput.rule != nil, isTabPresetOptedIn || functionInput.awaitsRelease else { return nil }

    let isSource = event.keyCode == kVK_Tab && (event.type == .keyDown || event.type == .keyUp)
    let target = (isSource || functionInput.active) ? Self.tabEventTarget(
      frontmost: tabHost.frontmost(), eventPID: event.event.getIntegerValueField(.eventTargetUnixProcessID),
    ) : nil
    let eligible = target != nil && (tabTarget == nil || target == tabTarget) && isTabPresetOptedIn
      && event.event.timestamp >= tabArmedAt && activationBlocker == nil && !input.logicalControl
      && input.session.holdDeadline == nil && layerInput.target == nil && !layerInput.awaitsSuppressedRelease
    if functionInput.active, !eligible { cancelFunctionHold() }
    if let previous = functionTarget, tabHost.frontmost() != previous { releaseFunctionPairs(from: previous) }
    do {
      let emitter = functionEmitter
      let result = try functionInput.route(event, eligible: eligible, emit: emitter)
      if isSource, event.type == .keyDown, !event.isRepeat, functionInput.active, tabTarget == nil {
        tabTarget = target
        functionTarget = target
        tabAttempt += 1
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
          guard keyboard.isRemappingTapEnabled, activationBlocker == nil, tabHost.frontmost() == tabTarget else {
            cancelFunctionHold()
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

  private func routeTab(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    guard isTabPresetOptedIn || tabInput.awaitsSuppressedRelease else { return true }
    guard let code = UInt16(exactly: event.keyCode), event.type == .keyDown || event.type == .keyUp else {
      if isTabPresetOptedIn, tabInput.pendingTab { tabOutcome = .cancelled }
      tabInput.cancel()
      return true
    }

    let tab = UInt16(kVK_Tab)
    let timestamp = event.event.timestamp
    let isCandidate = code == tab || tabTarget != nil
    var target: MomentaryLayerInput.Target?
    var rejection: TabOutcome?
    if isCandidate, isTabPresetOptedIn {
      if timestamp < tabArmedAt { rejection = .rejectedStale }
      else if layerInput.target != nil || layerInput.awaitsSuppressedRelease || input.logicalControl || input.session.holdDeadline != nil {
        rejection = .rejectedOwnership
      } else if activationBlocker != nil { rejection = .rejectedBlocker }
      else {
        target = Self.tabEventTarget(frontmost: tabHost.frontmost(),
                                     eventPID: event.event.getIntegerValueField(.eventTargetUnixProcessID))
        if target == nil { rejection = .rejectedTarget }
      }
    }
    let phase: ModifierRemapping.Event.Phase = event.type == .keyUp ? .up : event.isRepeat ? .repeated : .down
    let wasPending = tabInput.pendingTab
    let initial = code == tab && phase == .down && tabTarget == nil
    let result = Self.routeTab(.init(keyCode: code, phase: phase), at: .nanoseconds(timestamp), flags: event.event.flags,
                               input: &tabInput, original: &tabTarget, eligibleTarget: target)
    if isTabPresetOptedIn {
      if initial {
        tabAttempt += 1
        if !result.forwardsInput { tabOutcome = .claimed }
        else if let rejection { tabOutcome = rejection }
        else { tabOutcome = event.event.flags.intersection(Self.tabModifiers).isEmpty ? .rejectedOwnership : .rejectedModifiers }
      } else if wasPending, !tabInput.pendingTab, result.effect == nil { tabOutcome = .cancelled }
      else if code == tab, tabOutcome == .noTabCallback { tabOutcome = .noInitialDown }
    }
    if let effect = result.effect, let target { performTabEffect(effect, target: target) }
    return result.forwardsInput
  }

  nonisolated static func routeTab(
    _ event: ModifierRemapping.Event, at time: Duration, flags: CGEventFlags,
    input: inout TabHoldInput, original: inout MomentaryLayerInput.Target?, eligibleTarget: MomentaryLayerInput.Target?,
  ) -> TabHoldInput.Decision {
    if original != eligibleTarget { input.cancel() }
    let result = input.receive(event, at: time, isUnmodified: flags.intersection(tabModifiers).isEmpty,
                               isEligible: eligibleTarget != nil)
    if event.keyCode == kVK_Tab {
      if event.phase == .down, !result.forwardsInput, original == nil { original = eligibleTarget }
      if event.phase == .up { original = nil }
    }
    return result
  }

  nonisolated static func tabEventTarget(
    frontmost: MomentaryLayerInput.Target?, eventPID: Int64,
  ) -> MomentaryLayerInput.Target? {
    guard let frontmost, frontmost.pid > 0, eventPID == 0 || eventPID == Int64(frontmost.pid) else { return nil }

    return frontmost
  }

  private func performTabEffect(_ effect: TabHoldInput.Effect, target: MomentaryLayerInput.Target) {
    guard tabHost.frontmost() == target, activationBlocker == nil else {
      tabOutcome = .cancelled
      return
    }

    switch effect {
    case let .tap(key):
      do {
        let flags: CGEventFlags = []
        let down = try poster.createEvent(keyCode: key, action: .down, flags: flags)
        let up = try poster.createEvent(keyCode: key, action: .up, flags: flags)
        tabHost.post(down, target.pid)
        tabHost.post(up, target.pid)
        tabOutcome = .dispatched
      } catch {
        tabOutcome = .cancelled
        tabPresetStatus = "Could not prepare the replacement Tab"
      }
    case .openSpotlight, .openRex:
      tabOutcome = .queued
      tabHost.enqueue { [weak self, tabGeneration, tabAttempt] in
        guard let self else { return }
        guard self.tabGeneration == tabGeneration, isTabPresetOptedIn,
              keyboard.isRemappingTapEnabled, activationBlocker == nil,
              tabHost.frontmost() == target
        else {
          if self.tabAttempt == tabAttempt { tabOutcome = .cancelled }
          return
        }

        if self.tabAttempt == tabAttempt { tabOutcome = .dispatched }
        do {
          if effect == .openSpotlight { try tabHost.openSpotlight() }
          else { try await tabHost.openRex() }
        } catch {
          if self.tabAttempt == tabAttempt { tabOutcome = .launchFailed }
          if self.tabGeneration == tabGeneration { tabPresetStatus = error.localizedDescription }
        }
      }
    }
  }

  nonisolated static func route(
    _ event: MachPortSystem.InterceptedEvent, at time: Duration,
    escape: inout ModifierRemapInput, escapeDelivery: inout ModifierRemapping.OutputDelivery,
    drainingEscape: Bool, layer: inout MomentaryLayerInput, frontmost: () -> MomentaryLayerInput.Target?,
    postEscape: (ModifierRemapping.Event, CGEventFlags) throws -> Void, postLayer: MomentaryLayerInput.Post,
  ) -> (forwards: Bool, failed: Bool, escapeFailed: Bool) {
    if escape.session.rule != nil || drainingEscape || escape.reconciledRelease {
      let decision = escape.route(event, at: time, draining: drainingEscape, delivery: &escapeDelivery, post: postEscape)
      if decision.failed {
        let flags = escape.logicalControl ? escape.forwardedFlags : event.event.flags
        let cleanedUp = layer.replace(with: nil, flags: flags, post: postLayer)
        let forwards = decision.forwards && layer.route(event, at: time, frontmost: nil, post: postLayer).forwards
        return (forwards, !cleanedUp, true)
      }
      if !decision.forwards { return (false, false, false) }
      if event.type == .keyUp, event.event.type == .keyDown { return (true, false, false) }
    }
    guard event.type == .keyDown || event.type == .keyUp,
          layer.layer != nil || layer.awaitsSuppressedRelease || layer.hasPendingCleanup || layer.hasReconciledReleases
    else { return (true, false, false) }

    let decision = layer.route(event, at: time, frontmost: layer.layer == nil ? nil : frontmost(), post: postLayer)
    if layer.hasPendingCleanup, !layer.awaitsSuppressedRelease, !decision.failed {
      _ = layer.releaseOutput(flags: event.event.flags, post: postLayer)
    }
    return (decision.forwards, decision.failed, false)
  }

  private func replaceLayer(with layer: ModifierRemapping.MomentaryLayer?) -> Bool {
    let cleanedUp = layerInput.replace(with: layer, flags: cleanupFlags, post: layerPoster)
    if layer != nil, cleanedUp { rebaseLayer(streamGap: !keyboard.isRemappingTapEnabled) }
    finishOrDrain()
    return cleanedUp
  }

  private func layerFocusChanged(to target: MomentaryLayerInput.Target?) {
    tabGeneration += 1
    tabArmedAt = DispatchTime.now().uptimeNanoseconds
    if tabOutcome == .queued { tabOutcome = .cancelled }
    if tabTarget != target {
      cancelFunctionHold()
      if isTabPresetOptedIn, tabInput.pendingTab { tabOutcome = .cancelled }
      tabInput.cancel()
    }
    if let previous = functionTarget, previous != target { releaseFunctionPairs(from: previous) }
    if wantsTap, tabHost.secureInput() {
      suspendForSecureInput()
      return
    }
    if layerInput.hasPendingCleanup { retryLayerCleanup() }
    guard let previous = layerInput.target, previous != target, let layer = layerInput.layer else { return }

    if !layerInput.replace(with: layer, flags: cleanupFlags, post: layerPoster) {
      layerStatus = "Momentary layer stopped: keypad cleanup failed"
      finishOrDrain()
    }
  }

  private func retryLayerCleanup() {
    guard layerInput.hasPendingCleanup else { return }

    if layerInput.releaseOutput(flags: cleanupFlags, post: layerPoster) {
      layerStatus = "Momentary layer is off; keypad cleanup completed"
      finishOrDrain()
    }
  }

  private func rebaseLayer(streamGap: Bool, retaining arrivingUp: UInt16? = nil) {
    let keys = layerInput.baselineKeys(for: layerInput.layer)
    let held = keys.filter { $0 == arrivingUp || CGEventSource.keyState(.hidSystemState, key: $0) }
    layerInput.reset(held: held, armedAt: DispatchTime.now().uptimeNanoseconds, streamGap: streamGap)
  }

  private var cleanupFlags: CGEventFlags {
    input.session.rule != nil ? input.forwardedFlags : CGEventSource.flagsState(.hidSystemState)
  }

  static func target(for app: NSRunningApplication?) -> MomentaryLayerInput.Target? {
    MomentaryLayerInput.Target(app)
  }

  static func matchesLayerTarget(_ target: MomentaryLayerInput.Target, application: NSRunningApplication?) throws -> Bool {
    guard let application, !application.isTerminated, application.processIdentifier == target.pid else { return false }

    switch target.identity {
    case let .undated(original):
      return !original.isTerminated && original == application
    case let .launched(date):
      guard let current = application.launchDate else { throw LayerPostFailure.targetUnavailable }

      return current == date
    }
  }

  private var layerPoster: MomentaryLayerInput.Post {
    let poster = poster
    return { edge, flags, target in
      let app = NSRunningApplication(processIdentifier: target.pid)
      if app == nil, kill(target.pid, 0) == 0 || errno != ESRCH { throw LayerPostFailure.targetUnavailable }
      guard try Self.matchesLayerTarget(target, application: app) else {
        if edge.phase == .up { return }
        throw LayerPostFailure.targetUnavailable
      }

      if edge.phase == .down, MomentaryLayerInput.keypadDigits.contains(edge.keyCode),
         CGEventSource.keyState(.hidSystemState, key: edge.keyCode)
      {
        throw LayerPostFailure.physicalKeyHeld
      }
      if edge.phase != .up, IsSecureEventInputEnabled() { throw LayerPostFailure.secureInput }
      guard CGPreflightPostEventAccess() else { throw LayerPostFailure.permissionLost }

      try poster.createEvent(
        keyCode: edge.keyCode, action: edge.phase == .up ? .up : .down, flags: flags,
        isRepeat: edge.phase == .repeated,
      )
      .postToPid(target.pid)
    }
  }

  private enum LayerPostFailure: Error { case targetUnavailable, physicalKeyHeld, permissionLost, secureInput }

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
    _ event: ModifierRemapping.Event, flags: CGEventFlags, using poster: MachPortSystem.KeyboardEventPoster, proxy: CGEventTapProxy? = nil,
  ) throws {
    if event.phase != .up, IsSecureEventInputEnabled() { throw LayerPostFailure.secureInput }
    guard CGPreflightPostEventAccess() else { throw LayerPostFailure.permissionLost }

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
    input.arm(held: held, flags: CGEventSource.flagsState(.hidSystemState),
              at: DispatchTime.now().uptimeNanoseconds, streamGap: streamGap)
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
    refreshPhysicalState()
    _ = input.session.updateRule(nil)
    return recoverOutput()
  }

  private func finishOrDrain() {
    updateDrainState()
    if !wantsTap, !isDraining, !isLayerDraining, !isTabPresetDraining { stopTap() }
  }

  private func updateDrainState() {
    let hasTap = keyboard.isRemappingTapEnabled
    isDraining = hasTap && input.session.rule == nil && input.session.awaitsSuppressedRelease
    isLayerDraining = hasTap && layerInput.layer == nil && layerInput.awaitsSuppressedRelease
    isTabPresetDraining = hasTap && !isTabPresetOptedIn && (tabInput.awaitsSuppressedRelease || functionInput.awaitsRelease)
  }

  private func stopTap() {
    do { try functionInput.releasePairs(emit: functionEmitter) }
    catch { tabPresetStatus = "Could not release a translated key" }
    isDraining = false
    isLayerDraining = false
    isTabPresetDraining = false
    keyboard.stopRemapping()
    if !isOptedIn, !isLayerOptedIn, !isTabPresetOptedIn, !layerInput.hasPendingCleanup { removeBoundaryObservers() }
  }

  private func releaseFunctionPairs(from target: MomentaryLayerInput.Target) {
    let post = layerPoster
    do {
      try functionInput.releasePairs(includeUntranslated: true) { code, _, flags, _ in
        try post(.init(keyCode: code, phase: .up), flags, target)
      }
      functionTarget = nil
    } catch {
      tabPresetStatus = "Could not release a translated key in the previous application"
    }
  }

  private func recoverAndStopTap(_ message: String? = nil, code: TabReason = .notOptedIn) {
    if let message, isTabPresetOptedIn { cancelTabHold(message, code: code) }
    if let message, isLayerOptedIn { layerStatus = message }
    let cleanedUp = clearPressState()
    stopTap()
    if let message {
      status = cleanedUp ? message : "Press and release Left Control if it stays active"
      log.info("\(message, privacy: .public)")
    }
  }

  private func pauseAndDrain(_ message: String, code: TabReason = .outputFailure) {
    if isTabPresetOptedIn { cancelTabHold(message, code: code) }
    if isLayerOptedIn { layerStatus = message }
    status = clearPressState() ? message : "Press and release Left Control if it stays active"
    finishOrDrain()
    log.info("\(message, privacy: .public)")
  }

  private func suspendForSecureInput() {
    reconcileAfterSecureInput = true
    escapeSuspended = isOptedIn
    layerSuspended = isLayerOptedIn
    pauseAndDrain("Remapping paused by Secure Event Input; disable and re-enable to resume", code: .secureInput)
  }

  private func suspendForDiscontinuity(_ message: String, code: TabReason) {
    escapeSuspended = isOptedIn
    layerSuspended = isLayerOptedIn
    recoverAndStopTap(message, code: code)
  }

  private func disrupted(_: MachPortSystem.EventTap.Disruption) {
    if quitReply != nil {
      Task { [weak self] in self?.finishQuit() }
    } else {
      suspendForDiscontinuity("Modifier remap tap was interrupted; disable and re-enable to resume", code: .interrupted)
    }
  }
}
