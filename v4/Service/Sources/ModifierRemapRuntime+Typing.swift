import CoreGraphics
import Dispatch
import MachPortSystem
import ModifierRemappingFeature

@MainActor
extension ModifierRemapRuntime {
  private var protectsCurrentInput: Bool {
    multiInput.typingProtectionEnabled || idleLetterPress != nil
  }

  func routeMultiModifier(
    _ event: MachPortSystem.InterceptedEvent, at time: Duration, enabled: Bool, physicalMatchEligible: Bool,
  ) -> Bool? {
    guard multiInput.isActive || multiInput.awaitsSuppressedRelease else { return nil }

    let code = UInt16(exactly: event.keyCode) ?? .max
    if protectsCurrentInput {
      guard event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return nil }

      if reconcileAfterSecureInput {
        return !multiInput.consumeDiscardedEdge(code, type: event.type, isRepeat: event.isRepeat)
      }
    }
    do {
      if !enabled {
        cancelIdleLetter()
        return try drainMultiEdge(event, code: code)
      }
      return try routeActiveMultiModifier(event, code: code, at: time, physicalMatchEligible: physicalMatchEligible)
    } catch {
      status = "Modifier remaps stopped after dual-role output failed"
      _ = clearEscapePressState()
      return false
    }
  }

  private func routeActiveMultiModifier(
    _ event: MachPortSystem.InterceptedEvent, code: UInt16, at now: Duration, physicalMatchEligible: Bool,
  ) throws -> Bool {
    // A traditional press already in flight keeps callback timing when protection is enabled.
    let canStartProtectedPress = multiInput.typingProtectionEnabled && !multiInput.hasHold
    let time = idleLetterPress != nil || canStartProtectedPress ? physicalTime(for: event, at: now) : now
    let startsHold = try resolveIdleLetter(event, code: code, at: time, canTap: physicalMatchEligible)
    if startsHold || (event.type == .keyDown && !event.isRepeat && idleLetterPress == nil) {
      multiInput.refreshPhysicalFlags(event.event.flags)
      try sendMulti(multiInput.advance(to: time), proxy: event.proxy)
    }
    let decision = multiDecision(for: event, code: code, at: time, physicalMatchEligible: physicalMatchEligible)
    try sendMulti(decision.output, proxy: event.proxy)
    guard decision.forwardsInput else { return false }

    event.event.flags = multiInput.forwardedFlags(event.event.flags)
    return true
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
    let modifiedShortcut = sourceDown && !flags.isDisjoint(with: shortcutModifiers) && !claimedShortcut
    let functionShortcut = sourceDown && flags.contains(.maskSecondaryFn)
    let idlePress = typingKey && sourceDown && !claimedShortcut && !protectsSource
      ? makeIdleLetter(code: code, event: event) : nil
    let decision = multiInput.receive(
      code: code, type: event.type, isRepeat: event.isRepeat, flags: event.event.flags, at: time,
      bypassDualRoleSource: claimedShortcut || modifiedShortcut || functionShortcut || protectsSource
        || importedContinuation,
      forwardBypassedSource: modifiedShortcut || functionShortcut || protectsSource || importedContinuation,
      deferredSource: idleLetterPress?.rule.source.keyCode,
    )
    if !decision.forwardsInput, let idlePress, multiInput.holdDeadlines[code] != nil {
      // Use the next physical edge to decide: a timer can run before an earlier queued key.
      idleLetterPress = idlePress
    }
    return decision
  }

  private func physicalTime(for event: MachPortSystem.InterceptedEvent, at now: Duration) -> Duration {
    let timestamp = event.event.timestamp
    let uptime = DispatchTime.now().uptimeNanoseconds
    guard timestamp > 0, timestamp <= uptime else { return now }

    return epoch.duration(to: clock.now) - .nanoseconds(Int64(clamping: uptime - timestamp))
  }

  private func makeIdleLetter(code: UInt16, event: MachPortSystem.InterceptedEvent) -> IdleLetterPress? {
    guard TypingProtection.letters.contains(code), !multiInput.hasHold, !functionInput.active,
          !input.logicalControl, input.session.holdDeadline == nil,
          keyboard.binding?.matcher.pendingChordCount ?? 0 == 0,
          keyboard.importedSession?.hasPendingPrefix != true, keyboard.peek == nil,
          let rule = multiInput.session.rules.first(where: { $0.source.keyCode == code }),
          let target = host.frontmost(), Self.matchesEventTarget(event, target: target)
    else { return nil }

    return .init(rule: rule, target: target, flags: event.event.flags)
  }

  private func resolveIdleLetter(
    _ event: MachPortSystem.InterceptedEvent, code: UInt16, at time: Duration, canTap: Bool,
  ) throws -> Bool {
    guard let idle = idleLetterPress else { return false }
    guard let deadline = multiInput.holdDeadlines[idle.rule.source.keyCode] else {
      idleLetterPress = nil
      return false
    }
    guard canTap, host.frontmost() == idle.target, Self.matchesEventTarget(event, target: idle.target) else {
      cancelIdleLetter()
      return false
    }

    let source = idle.rule.source.keyCode
    let unmodified = TypingProtection.isUnmodified(event.event.flags)
    if event.type == .keyUp, code == source {
      if idle.allowsTap, unmodified {
        try replayIdleLetter(idle, proxy: event.proxy)
      } else {
        cancelIdleLetter()
      }
      return false
    }
    let otherKeyDown = event.type == .keyDown && code != source
    if time >= deadline, otherKeyDown || event.type == .flagsChanged {
      idleLetterPress = nil
      multiInput.cancelTypingStreak()
      return true
    }
    if otherKeyDown, !event.isRepeat {
      try rollIdleLetter(idle, into: event, unmodified: unmodified)
    } else if event.type == .flagsChanged || !unmodified {
      idleLetterPress?.allowsTap = false
    }
    return false
  }

  private func rollIdleLetter(
    _ idle: IdleLetterPress, into event: MachPortSystem.InterceptedEvent, unmodified: Bool,
  ) throws {
    if idle.allowsTap, unmodified, !keyboard.claimsShortcut(event, flags: event.event.flags) {
      try replayIdleLetter(idle, proxy: event.proxy)
    } else {
      cancelIdleLetter()
    }
  }

  func cancelIdleLetter() {
    guard let idle = idleLetterPress else { return }

    idleLetterPress = nil
    _ = multiInput.discardPress(idle.rule.source.keyCode)
  }

  private func replayIdleLetter(_ idle: IdleLetterPress, proxy: CGEventTapProxy?) throws {
    cancelIdleLetter()
    multiInput.refreshPhysicalFlags(idle.flags)
    let code = idle.rule.tapKeyCode
    try sendMulti([.init(keyCode: code, phase: .down), .init(keyCode: code, phase: .up)], proxy: proxy)
  }

  func drainSkippedMultiEdge(_ event: MachPortSystem.InterceptedEvent) {
    guard event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
          let code = UInt16(exactly: event.keyCode) else { return }

    if event.type != .keyUp || idleLetterPress?.rule.source.keyCode == code {
      cancelIdleLetter()
    }
    guard event.type == .keyUp else { return }

    do {
      _ = try drainMultiEdge(event, code: code)
    } catch {
      pauseAndDrain("Modifier remaps stopped after dual-role release failed")
    }
  }

  private func drainMultiEdge(_ event: MachPortSystem.InterceptedEvent, code: UInt16) throws -> Bool {
    let decision = multiInput.drain(code: code, type: event.type, isRepeat: event.isRepeat)
    if !decision.output.isEmpty {
      multiInput.refreshPhysicalFlags(event.event.flags)
      try sendMulti(decision.output, proxy: event.proxy)
    }
    return decision.forwardsInput
  }

  func routeMultiPointer(_ event: MachPortSystem.InterceptedEvent) {
    guard protectsCurrentInput, event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
    guard !host.secureInput() else {
      cancelIdleLetter()
      return
    }

    if let idle = idleLetterPress, let deadline = multiInput.holdDeadlines[idle.rule.source.keyCode] {
      guard host.frontmost() == idle.target else {
        cancelIdleLetter()
        return
      }

      let time = physicalTime(for: event, at: epoch.duration(to: clock.now))
      if time >= deadline {
        idleLetterPress = nil
        multiInput.cancelTypingStreak()
        multiInput.refreshPhysicalFlags(event.event.flags)
        do {
          try sendMulti(multiInput.advance(to: time), proxy: event.proxy)
        } catch {
          pauseAndDrain("Modifier remaps stopped after dual-role hold output failed")
          return
        }
      }
    }
    event.event.flags = multiInput.forwardedFlags(event.event.flags)
  }

  private static func matchesEventTarget(_ event: MachPortSystem.InterceptedEvent, target: Target) -> Bool {
    let pid = event.event.getIntegerValueField(.eventTargetUnixProcessID)
    return pid == 0 || pid == Int64(target.pid)
  }
}
