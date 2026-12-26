import AppKit
import Configuration
import KeyboardTriggers
import MachPortSystem
import ModifierRemappingFeature
import OSLog

private struct NativeRouteMatch {
  let signature: KeyboardTriggers.Signature
  let matchingSignature: KeyboardTriggers.Signature
  let override: ModifierRemapping.Document.DualRoleRule.ShortcutOverride?
}

extension KeyboardActivation {
  func claimsImportedHeldContinuation(_ event: MachPortSystem.InterceptedEvent, flags: CGEventFlags) -> Bool {
    guard var imported = importedSession, imported.hasHeldPrefix,
          binding?.matcher.pendingChordCount == 0, event.event.flags == flags,
          let app = frontmost(), isPhysicalHoldEvent(event, app: app),
          let signature = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: flags.rawValue)
    else { return false }

    // Leave the real matcher to deliver replays and dispatch the continuation once.
    let decision = imported.keyDown(
      signature, isRepeat: false, bundle: app.bundleIdentifier, at: startedAt.duration(to: .now), mayBeginHold: false,
    )
    if case .exact = decision.match { return true }

    return decision.disposition == .suppress
  }

  func claimsShortcut(_ event: MachPortSystem.InterceptedEvent, flags: CGEventFlags) -> Bool {
    guard event.type == .keyDown, pending == nil, peek == nil, binding?.matcher.pressedLeader == nil,
          binding?.matcher.pendingChordCount == 0, importedSession?.hasPendingPrefix != true,
          importedSession?.hasHeldPrefix != true, !secureInput(),
          let app = frontmost(), let bundleID = app.bundleIdentifier else { return false }

    let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
    guard let keyCode = UInt16(exactly: event.logicalKeyCode) else { return false }

    let signature = KeyboardTriggers.Signature(
      keyCode: keyCode, flags: flags.intersection(modifiers).rawValue,
    )
    guard acceptsHold(signature, rawSignature: signature, event: event, app: app) else { return false }

    let time = startedAt.duration(to: sequenceNow())
    if var matcher = binding?.matcher {
      let decision = matcher.receive(signature, at: time, pid: app.processIdentifier, bundleID: bundleID)
      if decision != nil { return true }
    }
    guard originalLayout?.isCurrent == true, var imported = importedSession,
          let importedSignature = KeyboardTriggers.Signature(
            eventKeyCode: event.logicalKeyCode,
            flags: flags.rawValue,
          ) else { return false }

    let decision = imported.keyDown(importedSignature, isRepeat: false, bundle: bundleID, at: time)
    if case .exact = decision.match { return true }

    return decision.match == .partial && decision.disposition == .suppress
  }

  func match(
    _ event: MachPortSystem.InterceptedEvent,
    rawSignature: KeyboardTriggers.Signature?,
    physicalFlags: CGEventFlags,
    isContinuation: Bool,
    shortcutOverride: (UInt16) -> MultiModifierRemapInput.ShortcutOverrideMatch,
  ) -> Bool {
    guard let signature = Self.signature(for: event),
          let app = frontmost()
    else {
      resetImportedHold()
      return true
    }

    let physical = PeekKey(event)
    let heldCandidate = pressedLeader != nil || heldRoots.contains(signature)
    guard acceptsHold(signature, rawSignature: rawSignature, event: event, app: app) else {
      abandonSequence(replay: false)
      return true
    }

    if heldCandidate, !acceptsLeader(event, physical: physical, app: app) { return true }
    let continuingImportedHold = runningHeldWorkflow && importedSession?.hasHeldPrefix == true
    let tabDecorated = rawSignature?.keyCode == UInt16(exactly: event.keyCode) &&
      rawSignature.map { $0.flags & CGEventFlags.maskSecondaryFn.rawValue == 0 } == true &&
      rawSignature.map { $0.flags | CGEventFlags.maskSecondaryFn.rawValue } == signature.flags &&
      event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0 && isPhysicalPrefixEvent(event, app: app)
    if pending != nil, !(runningHeldWorkflow && heldCandidate), !continuingImportedHold {
      if !isContinuation, let physical, consumeBusy(event, app: app, physical: physical, flags: physicalFlags) {
        return false
      }
      return busyDestination(event, app: app, tabDecorated: tabDecorated)
    }
    if let leaderTarget, leaderTarget != app { abandonSequence(replay: false) }
    let overrideMatch = activeShortcutOverride(for: signature, event: event, shortcutOverride: shortcutOverride)
    if case .ambiguous = overrideMatch {
      return false
    }
    let override: ModifierRemapping.Document.DualRoleRule.ShortcutOverride? =
      if case let .matched(value) = overrideMatch { value } else { nil }
    let matchingSignature = override.map { translatedSignature($0).workflowSignature } ?? signature
    if pending == nil || continuingImportedHold {
      let disposition = matchImported(
        event,
        app: app,
        physical: override == nil && rawSignature == signature,
        tabDecorated: tabDecorated,
        physicalFlags: physicalFlags,
        isContinuation: isContinuation,
        signatureOverride: override.map { translatedSignature($0) },
      )
      if let disposition { return disposition == .passThrough }
    }
    return finishRoute(
      event, app: app, rawSignature: rawSignature, physical: physical,
      route: .init(signature: signature, matchingSignature: matchingSignature, override: override),
    )
  }

  private func finishRoute(
    _ event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication,
    rawSignature: KeyboardTriggers.Signature?,
    physical: PeekKey?,
    route: NativeRouteMatch,
  ) -> Bool {
    if route.override != nil {
      return matchNative(
        event, app: app, signature: route.matchingSignature, rawSignature: rawSignature, physical: physical,
      )
    }
    if claimOriginal(event, app: app) { return false }
    return matchNative(event, app: app, signature: route.signature, rawSignature: rawSignature, physical: physical)
  }

  private func activeShortcutOverride(
    for signature: KeyboardTriggers.Signature,
    event: MachPortSystem.InterceptedEvent,
    shortcutOverride: (UInt16) -> MultiModifierRemapInput.ShortcutOverrideMatch,
  ) -> MultiModifierRemapInput.ShortcutOverrideMatch {
    guard binding?.matcher.pendingChordCount == 0, binding?.matcher.pressedLeader == nil else { return .none }

    let match = shortcutOverride(signature.keyCode)
    guard case .ambiguous = match else { return match }

    leader.own(
      keyCode: UInt16(exactly: event.keyCode) ?? signature.keyCode,
      keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
      sourcePID: event.event.getIntegerValueField(.eventSourceUnixProcessID),
    )
    return .ambiguous
  }

  private func translatedSignature(
    _ override: ModifierRemapping.Document.DualRoleRule.ShortcutOverride,
  ) -> KeyboardTriggers.Signature {
    let flags = override.modifiers.reduce(into: CGEventFlags.maskNonCoalesced) {
      $0.formUnion($1.workflowModifier.flags)
    }
    return KeyboardTriggers.Signature(keyCode: override.outputKeyCode, flags: flags.rawValue)
  }

  private func acceptsLeader(
    _ event: MachPortSystem.InterceptedEvent, physical: PeekKey?, app: NSRunningApplication,
  ) -> Bool {
    guard let physical, event.type == .keyDown, !secureInput(),
          pressedLeader.map({ $0.keyboardType == physical.keyboardType }) ?? true else { return false }

    let targetPID = event.event.getIntegerValueField(.eventTargetUnixProcessID)
    return targetPID <= 0 || targetPID == app.processIdentifier
  }

  private func acceptsHold(
    _ signature: KeyboardTriggers.Signature, rawSignature: KeyboardTriggers.Signature?,
    event: MachPortSystem.InterceptedEvent, app: NSRunningApplication,
  ) -> Bool {
    guard let bundle = app.bundleIdentifier,
          let route = guardedHoldRoots[binding?.matcher.pressedLeader ?? signature]?
            .first(where: { $0.leaderKey == true && $0.matchesScope(bundle) }) else { return true }

    return rawSignature == signature && isPhysicalHoldEvent(event, app: app) &&
      canBeginGuardedHold(route.keys[0].signature, bundle: bundle)
  }

  private func consumeBusy(
    _ event: MachPortSystem.InterceptedEvent, app: NSRunningApplication, physical: PeekKey,
    flags physicalFlags: CGEventFlags,
  ) -> Bool {
    // Probe a copy: consume mapped presses without advancing a prefix or queuing another effect.
    guard binding?.matcher.pendingChordCount == 0,
          var session = importedSession, !session.hasPendingPrefix,
          let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue),
          case let decision = session.keyDown(key, isRepeat: false, bundle: app.bundleIdentifier),
          decision.disposition == .suppress, case let .exact(id) = decision.match,
          !desktopIDs.contains(id), !heldFocusIDs.contains(id), !lastAppIDs.contains(id),
          requiredModes[id] == nil, inactiveFallbacks[id] == nil,
          !pinnedWindowIDs.contains(id) || binding?.runWindow != nil,
          !guardedInputIDs.contains(id) || pinnedWindowIDs
            .contains(id) || (binding?.runMatchedMenu != nil && canPost()),
          Self.trustedModifiers(physicalFlags, mapped: event.event.flags), isPhysicalPrefixEvent(event, app: app),
          hasAccess() else { return false }

    matchedForDiagnostics = id
    RunDiagnostics.active?.record("busy dropped", workflow: id)
    leader.own(keyCode: key.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
    return true
  }

  private func busyDestination(
    _ event: MachPortSystem.InterceptedEvent, app: NSRunningApplication, tabDecorated: Bool,
  ) -> Bool {
    let queue = (desktopPending || heldFocusPending && tabDecorated) && nextDesktops.count < 16
    guard queue || heldFocusPending && tabDecorated, originalLayout?.isCurrent == true, !secureInput(),
          event.type == .keyDown, !event.isRepeat,
          let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue),
          var session = importedSession,
          case let .exact(id) = session.keyDown(key, isRepeat: false, bundle: app.bundleIdentifier).match,
          (queue && desktopIDs.contains(id)) || (heldFocusPending && tabDecorated && heldFocusIDs.contains(id))
    else {
      resetImportedHold()
      return true
    }

    importedSession = session
    matchedForDiagnostics = id
    if queue {
      nextDesktops.append(id)
    } else {
      RunDiagnostics.active?.record("busy dropped", workflow: id)
    }
    if let code = UInt16(exactly: event.keyCode) {
      leader.own(
        keyCode: code,
        keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
        sourcePID: 0,
      )
    }
    return false
  }

  private func claimOriginal(_ event: MachPortSystem.InterceptedEvent, app: NSRunningApplication) -> Bool {
    guard pending == nil, binding?.matcher.pendingChordCount == 0, let run = binding?.run,
          let id = original.claim(
            code: event.logicalKeyCode,
            flags: event.event.flags,
            bundleID: app.bundleIdentifier,
            layoutIsCurrent: originalLayout?.isCurrent == true,
          ) else { return false }

    enqueue(id, pid: app.processIdentifier, matching: app, run: run)
    return true
  }

  private func matchNative(
    _ event: MachPortSystem.InterceptedEvent, app: NSRunningApplication, signature: KeyboardTriggers.Signature,
    rawSignature: KeyboardTriggers.Signature?, physical: PeekKey?,
  ) -> Bool {
    let now = sequenceNow()
    guard let decision = binding?.matcher.decide(
      signature,
      at: startedAt.duration(to: now),
      pid: app.processIdentifier,
      bundleID: app.bundleIdentifier,
    )
    else { return true }

    if pending != nil, binding?.matcher.pressedLeader == nil {
      abandonSequence(replay: true)
      return true
    }

    let needsReplay = decision.match == .partial || !leader.prefix.isEmpty
    if decision.disposition == .suppress, decision.match != .unavailable, needsReplay, !canPost() {
      abandonSequence(replay: false)
      return true
    }

    let previousTarget = leaderTarget
    leaderTimeout?.cancel()
    leaderTimeout = nil
    leaderDeadline = nil
    leaderTarget = nil
    if case let .exact(id) = decision.match { matchedForDiagnostics = id }
    if case let .exact(id) = decision.match, let binding, let command = binding.peeks[id] {
      replay(leader.takePrefix(), to: previousTarget)
      guard peek == nil, event.type == .keyDown, signature == rawSignature, let key = PeekKey(event),
            !secureInput()
      else {
        return true
      }

      peek = Peek(
        key: key,
        at: event.event.timestamp,
        command: command,
        source: app,
        perform: binding.pressPeek,
      )
      return false
    }
    let unused = leader.receive(
      signature, decision: decision, physicalCode: UInt16(exactly: event.keyCode), trackPair: event.type == .keyDown,
      extendsPrefix: (binding?.matcher.pendingChordCount ?? 0) > 1,
      completesLeader: binding?.matcher.completesLeader(decision) == true,
      keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
      sourcePID: event.event.getIntegerValueField(.eventSourceUnixProcessID),
    )
    replay(unused, to: previousTarget)
    finishLeader(decision, app: app, physical: physical, signature: signature, now: now)
    return decision.disposition == .passThrough
  }

  private func finishLeader(
    _ decision: KeyboardTriggers.Decision, app: NSRunningApplication, physical: PeekKey?,
    signature: KeyboardTriggers.Signature, now: ContinuousClock.Instant,
  ) {
    if binding?.matcher.pressedLeader != nil {
      if decision.match == .partial { pressedLeader = physical }
      leaderTarget = app
    } else if !leader.prefix.isEmpty {
      pressedLeader = nil
      leaderTarget = app
      let deadline = now + Self.sequenceTimeout
      leaderDeadline = deadline
      leaderTimeout = Task { [weak self] in
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        guard !Task.isCancelled else { return }

        self?.drainExpiredLeader()
      }
    } else { pressedLeader = nil }
    if case let .exact(id) = decision.match, let run = binding?.run {
      if pressedLeader != nil {
        if let physical, repeatableLeaders.contains(id) { heldRepeats[physical] = HeldRepeat(
          id: id,
          target: app,
          flags: signature.flags,
          window: nil,
        ) }
        dispatchHeld(id, to: app, run: run)
      } else if pending == nil { enqueue(id, pid: app.processIdentifier, matching: app, run: run) }
    }
  }
}

private extension ModifierRemapping.Modifier {
  var workflowModifier: KeyboardTriggers.Modifier {
    switch self {
    case .function: .function
    case .leftCommand: .leftCommand
    case .rightCommand: .rightCommand
    case .leftShift: .leftShift
    case .rightShift: .rightShift
    case .leftOption: .leftOption
    case .rightOption: .rightOption
    case .leftControl: .leftControl
    case .rightControl: .rightControl
    }
  }
}
