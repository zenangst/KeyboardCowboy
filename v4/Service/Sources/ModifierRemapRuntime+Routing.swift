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

  var activationBlocker: (reason: TabReason, message: String)? {
    if isV3Running() { return (.conflictingRuntime, "Quit Keyboard Cowboy v3, then disable and re-enable remapping") }
    if !host.hasAccess() {
      return (.permissions, "Remapping needs Input Monitoring and Accessibility")
    }
    if host.secureInput() { return (.secureInput, "Remapping paused by Secure Event Input") }
    return nil
  }

  func startTap() throws {
    guard recoverOutput() else { throw ModifierRemapping.OutputDelivery.Failure.recoveryRequired }

    reconcileAfterSecureInput = false
    if keyboard.isRemapping { keyboard.stopRemapping() }
    try keyboard.startRemapping(
      remap: { [weak self] event in self?.receive(event) ?? true },
      shortcutOverride: { [weak self] keyCode in self?.shortcutOverride(for: keyCode) ?? .none },
      forwardsContinuation: { [weak self] in self?.functionInput.forwardingContinuation == true },
      finishMatch: { [weak self] event, forwards in
        guard let self else { return forwards }

        do {
          return try functionInput.finishMatch(event, forwards: forwards, emit: functionEmitter)
        } catch {
          if event.keyCode == kVK_Escape {
            pauseAndDrain("Could not replay Escape")
          } else {
            disableTabHold(reason: "Could not replay the tap", code: .outputFailure)
          }
          return false
        }
      },
      ownedTabDown: { [weak self] in
        guard let self, isWorkflowHoldActive else { return }

        tabOutcome = .rejectedOwnership
      },
      invalidateHold: { [weak self] in
        guard let self else { return }

        multiInput.cancelTypingStreak()
        cancelFunctionHold()
      }, onDisruption: { [weak self] reason in self?.disrupted(reason) },
    )
    if functionInput.awaitsRelease { rebaseTab() }
    log.info("Shared keyboard remapping tap installed.")
    RunDiagnostics.active?.record("remap tapInstalled")
  }

  func receive(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    functionInput.beginEvent()
    if event.type.rawValue == NSEvent.EventType.systemDefined.rawValue,
       functionInput.rule == nil || !SystemFunctionInput.recognizesAuxiliary(event) { return true }
    reconcileRemapBoundary(for: event)
    let now = epoch.duration(to: clock.now)
    let poster = poster
    let physicalFlags = event.event.flags
    let functionForwards = routeFunction(event)
    var forwards = functionForwards ?? true
    let routesModifierInput = event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged
    let hasModifierRoute = input.session.rule != nil || isDraining || input.reconciledRelease
    if functionForwards == nil, routesModifierInput, hasModifierRoute {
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
    let dualRoleForwards = routesModifierInput
      ? routeMultiModifier(
        event, at: now, enabled: functionForwards != false && keyboard.pressedLeader == nil,
        physicalMatchEligible: forwards && functionForwards == nil && physicalFlags == event.event.flags,
      )
      : nil
    if let dualRoleForwards {
      forwards = forwards && dualRoleForwards
    }
    scheduleHold()
    scheduleMultiHold()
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

  private func reconcileRemapBoundary(for event: MachPortSystem.InterceptedEvent) {
    if host.secureInput() {
      if wantsTap { suspendForSecureInput() }
      return
    }
    guard reconcileAfterSecureInput else { return }

    reconcileAfterSecureInput = false
    let arrivingUp = event.type == .keyUp ? UInt16(exactly: event.keyCode) : nil
    rebaseEscape(streamGap: true, retaining: arrivingUp)
    if functionInput.awaitsRelease { rebaseTab(retaining: arrivingUp) }
    updateDrainState()
  }

  private func routeMultiModifier(
    _ event: MachPortSystem.InterceptedEvent, at time: Duration, enabled: Bool, physicalMatchEligible: Bool,
  ) -> Bool? {
    guard enabled, multiInput.isActive || multiInput.awaitsSuppressedRelease else { return nil }

    let code = UInt16(exactly: event.keyCode) ?? .max
    if multiInput.typingProtectionEnabled {
      guard event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return nil }

      if reconcileAfterSecureInput {
        return !multiInput.consumeDiscardedEdge(code, type: event.type, isRepeat: event.isRepeat)
      }
    }
    do {
      if event.type == .keyDown, !event.isRepeat {
        multiInput.refreshPhysicalFlags(event.event.flags)
        try sendMulti(multiInput.advance(to: time), proxy: event.proxy)
      }
      let decision = multiDecision(for: event, code: code, at: time, physicalMatchEligible: physicalMatchEligible)
      try sendMulti(decision.output, proxy: event.proxy)
      guard decision.forwardsInput else { return false }

      event.event.flags = multiInput.forwardedFlags(event.event.flags)
      return true
    } catch {
      status = "Modifier remaps stopped after dual-role output failed"
      _ = clearEscapePressState()
      return false
    }
  }

  private func multiDecision(
    for event: MachPortSystem.InterceptedEvent, code: UInt16, at time: Duration, physicalMatchEligible: Bool,
  ) -> ModifierRemapping.Decision {
    let sourceDown = event.type == .keyDown && !event.isRepeat && multiInput.session.rules.contains {
      $0.source.keyCode == code
    }
    let flags = multiInput.forwardedFlags(event.event.flags)
    let importedContinuation = sourceDown && physicalMatchEligible
      && keyboard.claimsImportedHeldContinuation(event, flags: flags)
    let typingKey = physicalMatchEligible && multiInput.typingProtectionEnabled
      && keyboard.importedSession?.hasHeldPrefix != true
      && TypingProtection.isTypingKeyDown(event, flags: flags)
    let claimedShortcut = (sourceDown || typingKey) && keyboard.claimsShortcut(event, flags: flags)
    let inTypingStreak = typingKey && !claimedShortcut && multiInput.recordTypingKeyDown(at: event.event.timestamp)
    let protectsSource = sourceDown && inTypingStreak && TypingProtection.letters.contains(code)
    let shortcutModifiers: CGEventFlags = [.maskCommand, .maskShift]
    let modifiedShortcut = sourceDown && flags.intersection(shortcutModifiers) != [] && !claimedShortcut
    let functionShortcut = sourceDown && flags.contains(.maskSecondaryFn)
    return multiInput.receive(
      code: code, type: event.type, isRepeat: event.isRepeat, flags: event.event.flags, at: time,
      bypassDualRoleSource: claimedShortcut || modifiedShortcut || functionShortcut || protectsSource
        || importedContinuation,
      forwardBypassedSource: modifiedShortcut || functionShortcut || protectsSource || importedContinuation,
    )
  }

  func rebaseTab(retaining arrivingUp: UInt16? = nil) {
    tabArmedAt = DispatchTime.now().uptimeNanoseconds
    // Flags-changed edges cancel pending taps rather than entering the key-pair tracker.
    let modifiers = UInt16(kVK_RightCommand) ... UInt16(kVK_Function)
    let held = Set((UInt16(0) ... 255).filter {
      !modifiers.contains($0) && ($0 == arrivingUp || host.keyHeld($0))
    })
    functionInput.reconcile(held: held, nativeFn: host.keyHeld(UInt16(kVK_Function)))
  }

  var functionEmitter: SystemFunctionInput.Emit {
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
    emit: SystemFunctionInput.Emit,
  ) throws {
    guard forwards, input.type == .keyUp, input.event.type == .keyDown,
          let key = UInt16(exactly: input.logicalKeyCode) else { return }

    try emit(key, .keyDown, input.event.flags, input.proxy)
    input.event.type = .keyUp
  }

  func cancelFunctionHold(emitRelease: Bool = true) {
    functionTimer?.cancel()
    functionTimer = nil
    do {
      try functionInput.cancel(emit: emitRelease ? functionEmitter : { _, _, _, _ in })
    } catch {
      workflowHoldStatus = "Could not release the logical Fn key"
    }
  }

  func routeFunction(_ event: MachPortSystem.InterceptedEvent) -> Bool? {
    guard functionInput.rule != nil, isWorkflowHoldActive || functionInput.awaitsRelease else { return nil }

    let isSource = isTabSource(event)
    let target = functionTarget(for: event, isSource: isSource)
    if target != tabTarget { followFunctionFocus(to: target) }
    let eligible = functionEventIsEligible(event, target: target)
    let sourceKnown = isSource || !functionInput.active || host.keyHeld(UInt16(kVK_Tab))
    cancelIneligibleFunctionHold(eligible: eligible, sourceKnown: sourceKnown)
    releaseFunctionPairsIfFocusChanged()
    do {
      let emitter = functionEmitter
      let result = try functionInput.route(event, eligible: eligible, emit: emitter)
      updateFunctionRouteState(event, target: target, isSource: isSource)
      scheduleFunctionAdvance(emitter)
      return result
    } catch {
      disableTabHold(reason: "Could not deliver Tab / Fn output", code: .outputFailure)
      return isSource ? false : nil
    }
  }

  func shortcutOverride(
    for keyCode: UInt16,
  ) -> MultiModifierRemapInput.ShortcutOverrideMatch {
    multiInput.shortcutOverride(for: keyCode)
  }

  private func isTabSource(_ event: MachPortSystem.InterceptedEvent) -> Bool {
    event.keyCode == kVK_Tab && (event.type == .keyDown || event.type == .keyUp)
  }

  private func functionTarget(for event: MachPortSystem.InterceptedEvent, isSource: Bool) -> Target? {
    guard isSource || functionInput.active else { return nil }

    return Self.tabEventTarget(
      frontmost: host.frontmost(),
      eventPID: event.event.getIntegerValueField(.eventTargetUnixProcessID),
    )
  }

  private func functionEventIsEligible(_ event: MachPortSystem.InterceptedEvent, target: Target?) -> Bool {
    // A consumed digit's physical up can still carry the previous Space's target.
    let isCurrentTarget = target != nil && (tabTarget == nil || target == tabTarget)
      && event.event.timestamp >= tabArmedAt
    return (isCurrentTarget || functionInput.drainsConsumedPair(event)) && isWorkflowHoldActive
      && activationBlocker == nil && !input.logicalControl && input.session.holdDeadline == nil
  }

  private func cancelIneligibleFunctionHold(eligible: Bool, sourceKnown: Bool) {
    guard functionInput.active, !eligible || !sourceKnown else { return }

    keyboard.cancelDesktopDispatch()
    cancelFunctionHold(emitRelease: sourceKnown)
  }

  private func releaseFunctionPairsIfFocusChanged() {
    guard let previous = functionTarget, host.frontmost() != previous else { return }

    releaseFunctionPairs(from: previous)
  }

  private func updateFunctionRouteState(
    _ event: MachPortSystem.InterceptedEvent,
    target: Target?,
    isSource: Bool,
  ) {
    if isSource, event.type == .keyDown, !event.isRepeat, functionInput.active, tabTarget == nil {
      tabTarget = target
      functionTarget = target
      tabOutcome = .claimed
    }
    if isSource, event.type == .keyUp { tabTarget = nil }
    if !functionInput.awaitsRelease { functionTarget = nil }
  }

  private func scheduleFunctionAdvance(_ emitter: @escaping SystemFunctionInput.Emit) {
    guard let deadline = functionInput.deadline else {
      functionTimer?.cancel()
      functionTimer = nil
      return
    }
    guard functionTimer == nil else { return }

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

      do { try functionInput.advance(at: deadline, emit: emitter) } catch {
        disableTabHold(reason: "Could not deliver Fn", code: .outputFailure)
      }
    }
  }

  nonisolated static func tabEventTarget(
    frontmost: Target?, eventPID: Int64,
  ) -> Target? {
    guard let frontmost, frontmost.pid > 0, eventPID == 0 || eventPID == Int64(frontmost.pid) else { return nil }

    return frontmost
  }

  func focusChanged(to target: Target?) {
    multiInput.cancelTypingStreak()
    let shouldPreserveHeldFunction = target != host.frontmost() && functionInput.active
      && functionInput.canFollowFocus && isWorkflowHoldActive && keyboard.isRemappingTapEnabled
      && activationBlocker == nil && !host.secureInput() && !input.logicalControl
      && input.session.holdDeadline == nil && host.keyHeld(UInt16(kVK_Tab))
    if shouldPreserveHeldFunction {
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

  func followFunctionFocus(to target: Target?) {
    guard let target, functionInput.canFollowFocus, isWorkflowHoldActive,
          keyboard.isRemappingTapEnabled, activationBlocker == nil,
          host.frontmost() == target, host.keyHeld(UInt16(kVK_Tab)) else { return }

    tabTarget = target
    functionTarget = target
  }
}
