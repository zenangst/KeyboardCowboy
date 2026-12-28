import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import HostInput
import KeyboardTriggers
import KeyCodeSystem
import MachPortSystem
import ModifierRemappingFeature
import OSLog

extension KeyboardActivation {
  typealias Input = MachPortSystem.InterceptedEvent
  typealias RemapEvent = (Input) -> Bool
  typealias Finish = (Input, Bool) -> Bool
  struct EventContext {
    let rawSignature: KeyboardTriggers.Signature?
    let physicalFlags: CGEventFlags
    let physicalDown: Bool
    let incomingShell: ShellPrefix?
    let incomingTarget: ShellTarget?
    let requiresRemapping: Bool
    let forwardsContinuation: () -> Bool
    let ownsFreshPair: () -> Bool
    let shortcutOverride: (UInt16) -> MultiModifierRemapInput.ShortcutOverrideMatch
  }

  func handle(
    _ event: MachPortSystem.InterceptedEvent,
    remap: (MachPortSystem.InterceptedEvent) -> Bool,
    shortcutOverride: @escaping (UInt16) -> MultiModifierRemapInput.ShortcutOverrideMatch = { _ in .none },
    forwardsContinuation: @escaping () -> Bool = { false },
    ownsFreshPair: @escaping () -> Bool = { false },
    finishMatch: (MachPortSystem.InterceptedEvent, Bool) -> Bool = { _, forwards in forwards },
    ownedTabDown: () -> Void = {},
    requiresRemapping: Bool = false,
  ) -> Bool {
    var matchesForward = true
    let rawSignature = Self.signature(for: event)
    let physicalFlags = event.event.flags
    if event.type == .keyUp, shellPress == PeekKey(event) { shellPress = nil }
    let physicalDown = event.type == .keyDown && !event.isRepeat && event.event
      .getIntegerValueField(.eventSourceUnixProcessID) == 0
    if physicalDown, leaderDeadline != nil { drainExpiredLeader() }
    let incomingShell = shellPrefix.flatMap { $0.started.duration(to: .now) < Self.sequenceTimeout ? $0 : nil }
    let incomingTarget = sharedShellTarget
    if event.type == .keyDown, !event.isRepeat {
      shellPrefix = nil
      sharedShellTarget = nil
    }
    var precedingSignature = KeyboardTriggers.Signature(eventKeyCode: event.keyCode, flags: physicalFlags.rawValue)
    defer {
      if physicalDown, !shellReviews.isEmpty || !guardedHoldRoots.isEmpty {
        previousShellKey = precedingSignature
        if let precedingSignature, scopedScriptRoots.contains(precedingSignature) {
          previousShellTarget = frontmost().map { ($0, .now) }
        } else { previousShellTarget = nil }
      }
    }
    let context = EventContext(
      rawSignature: rawSignature, physicalFlags: physicalFlags, physicalDown: physicalDown,
      incomingShell: incomingShell, incomingTarget: incomingTarget,
      requiresRemapping: requiresRemapping, forwardsContinuation: forwardsContinuation,
      ownsFreshPair: ownsFreshPair,
      shortcutOverride: shortcutOverride,
    )
    var isContinuation = false
    var finishedMatch = false
    func finish(_ event: Input, _ forwards: Bool) -> Bool {
      finishedMatch = true
      return finishMatch(event, forwards)
    }
    let forwards = Self.route(event, remap: { event in
      beforeRemap(event, context: context, remap: remap, ownedTabDown: ownedTabDown, preceding: &precedingSignature)
    }, afterRemap: { event in
      afterRemap(event, context: context, isContinuation: &isContinuation, finishMatch: finish)
    }, match: { event in
      matchesForward = matchEvent(event, context: context, isContinuation: isContinuation, finishMatch: finish)
    }) && matchesForward
    // A remapped down may be consumed before the matcher can record its disposition.
    if !forwards, !finishedMatch { _ = finishMatch(event, false) }
    finishReplacementUp(event, forwarded: forwards)
    if let id = matchedForDiagnostics {
      matchedForDiagnostics = nil
      RunDiagnostics.active?.record(forwards ? "matched forwarded" : "matched suppressed", workflow: id)
    }
    return forwards
  }

  private func beforeRemap(
    _ event: Input, context: EventContext, remap: RemapEvent, ownedTabDown: () -> Void,
    preceding: inout KeyboardTriggers.Signature?,
  ) -> Bool {
    if drainsReleasedReplacement(event) {
      _ = remap(event)
      return false
    }
    guard prepare(event, physicalFlags: context.physicalFlags, remap: remap, ownedTabDown: ownedTabDown)
    else { return false }

    if let code = ownedCode(event) {
      handleOwned(event, code: code, context: context, remap: remap)
      return false
    }
    if event.type == .keyUp, let key = PeekKey(event) { heldRepeats.removeValue(forKey: key) }
    let tab = context.physicalDown && event.logicalKeyCode == kVK_Tab && event.event.flags.contains(.maskControl)
    if tab, !secureInput(), matchShared(event, commitMiss: false, context: context) {
      ownedTabDown()
      return false
    }
    let forwards = remap(event)
    if context.physicalDown, !shellReviews.isEmpty || !guardedHoldRoots.isEmpty {
      preceding = KeyboardTriggers.Signature(
        eventKeyCode: event.logicalKeyCode,
        flags: event.event.flags.rawValue,
      )
    }
    if !forwards {
      if rebinding.isDraining { rebinding.discardPair(for: event) }
      if importedSession?.hasHeldPrefix == true { resetImportedHold() }
    }
    return forwards
  }

  private func prepare(
    _ event: Input, physicalFlags: CGEventFlags, remap: RemapEvent, ownedTabDown: () -> Void,
  ) -> Bool {
    if receivePlaybackEdges(event, remap: remap, physicalFlags: physicalFlags) { return false }
    if pressedLeader != nil, secureInput() {
      abandonSequence(replay: false)
      heldQueue.removeAll()
      heldRepeats.removeAll()
    }
    if !event.isRepeat { rebinding.cancelRepeat() }
    if importedSession?.hasHeldPrefix != true {
      if event.type == .keyUp { importedSession?.keyUp() }
      if event.type == .flagsChanged { importedSession?.flagsChanged() }
    }
    if original.suppressRepeat(event.type, isRepeat: event.isRepeat) { return false }
    guard let peek else { return true }

    return handlePeek(peek, event: event, remap: remap, ownedTabDown: ownedTabDown)
  }

  private func handlePeek(_ peek: Peek, event: Input, remap: RemapEvent, ownedTabDown: () -> Void) -> Bool {
    switch peek.receive(event, release: binding?.releasePeek) {
    case .released:
      // A remap enabled mid-press may have sampled this key as held.
      // Let it observe the release without forwarding the owned edge.
      _ = remap(event)
      Task { [weak self, weak peek] in
        await peek?.finish()
        guard let self, let peek, self.peek === peek else { return }

        self.peek = nil
        refreshTap()
      }
      return false
    case .suppress:
      if event.keyCode == kVK_Tab, event.type == .keyDown, !event.isRepeat { ownedTabDown() }
      return false
    case .unrelated: return true
    }
  }

  private func afterRemap(
    _ event: Input, context: EventContext, isContinuation: inout Bool, finishMatch: Finish,
  ) -> Bool? {
    observeModifiers(event)
    if importedSession?.hasHeldPrefix == true {
      switch updateHold(event, context: context) {
      case .reset: return nil
      case .suppress: return false
      case .proceed: break
      }
    }
    isContinuation = observeIncoming(event)
    if matchShared(event, commitMiss: true, context: context) { return finishMatch(event, false) }
    if let disposition = rebind(event, context: context, isContinuation: isContinuation, finishMatch: finishMatch) {
      return disposition
    }
    if event.type != .keyUp, event.event.type == .keyUp { importedSession?.keyUp() }
    if context.forwardsContinuation() { return true }
    if event.isRepeat, let shellPress, shellPress == PeekKey(event) { return false }
    if event.type == .keyDown, event.isRepeat, importedSession != nil {
      return matchImported(event, app: frontmost()) != .suppress
    }
    return nil
  }

  private func observeModifiers(_ event: Input) {
    if event.event.type == .flagsChanged {
      binding?.matcher.modifiersChanged(flags: event.event.flags.rawValue)
      sharedSession?.modifiersChanged(flags: event.event.flags.rawValue, at: startedAt.duration(to: .now))
      newWindowIncomingSession?.modifiersChanged(flags: event.event.flags.rawValue)
    }
  }

  private enum HoldResult { case reset, suppress, proceed }
  private func updateHold(_ event: Input, context: EventContext) -> HoldResult {
    guard !context.forwardsContinuation(), !context.requiresRemapping || isRemapping,
          let app = frontmost(), isPhysicalHoldEvent(event, app: app), context.physicalFlags == event.event.flags,
          let signature = KeyboardTriggers.Signature(
            eventKeyCode: event.logicalKeyCode,
            flags: event.event.flags.rawValue,
          )
    else {
      resetImportedHold()
      return .reset
    }

    let now = startedAt.duration(to: .now)
    let decision: KeyboardTriggers.Decision? = switch event.type {
    case .keyUp: importedSession?.keyUp(signature, at: now)
    case .flagsChanged: importedSession?.flagsChanged(signature, at: now)
    default: nil
    }
    if let decision {
      replay(decision.replayTaps, to: app)
      if importedSession?.hasHeldPrefix != true { importedHoldTarget = nil }
      if decision.disposition == .suppress { return .suppress }
    }
    return .proceed
  }

  private func observeIncoming(_ event: Input) -> Bool {
    // Observe even a prefix consumed by the shared matcher, without claiming its input.
    guard incomingSession != nil, event.event.type == .keyDown, !event.isRepeat,
          let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue)
    else { return false }

    let match = incomingSession?.receive(
      key,
      at: startedAt.duration(to: .now),
      frontmostBundleIdentifier: frontmost()?.bundleIdentifier,
    )
    if case .exact = match { return true }
    return (incomingSession?.pendingChordCount ?? 0) > 1
  }

  private func rebind(
    _ event: Input, context: EventContext, isContinuation: Bool, finishMatch: Finish,
  ) -> Bool? {
    if rebinding.isInstalled || rebinding.isDraining {
      let app = frontmost()
      let target = replacementTarget(for: event, app: app)
      let disposition = rebinding.receive(
        event,
        bundle: app?.bundleIdentifier,
        secure: secureInput(),
        target: target,
        modeActivation: modeActivation,
        mayBegin: target != nil && !isContinuation && !context.forwardsContinuation() &&
          (!context.requiresRemapping || isRemapping) && pending == nil && peek == nil &&
          binding?.matcher.pendingChordCount == 0
          && importedSession?.hasPendingPrefix != true && originalLayout?
          .isCurrent == true,
      )
      switch disposition {
      case let .dispatchRepeat(down):
        if let app, let target, ModifierRemapRuntime.target(for: frontmost()) == target, !secureInput(), canPost() {
          let pinned = context.forwardsContinuation() || PeekKey(event).map { replacementDowns[$0] != nil } == true
          postPlaybackEvent(down, app, pinned ? .originalApp : .systemWide)
        }
        return false
      case .suppress: return false
      case let .forward(notification):
        if let notification {
          Task { @MainActor [presentNotification] in
            _ = presentNotification(notification.id, .success(notification.name))
          }
        }
        if event.type == .keyDown { resetImportedHold() }
        if !rebinding.isDraining, binding?.intercepts != true, !isRemapping {
          Task { [weak self] in self?.refreshTap() }
        }
        return finishReplacementForward(event, target: target, remapperOwnsPair: context.ownsFreshPair(),
                                        finishMatch: finishMatch)
      case .unhandled: break
      }
    }
    return nil
  }

  private func matchEvent(_ event: Input, context: EventContext, isContinuation: Bool, finishMatch: Finish) -> Bool {
    // A fail-open remap may have stopped its tap during the callback.
    guard !context.forwardsContinuation(), !context.requiresRemapping || isRemapping else { return true }

    if !event.isRepeat, let runShell, let match = shellMatch(
      event,
      physicalFlags: context.physicalFlags,
      prefix: context.incomingShell,
      isContinuation: isContinuation,
    ) {
      if case let .run(id, app, review) = match {
        dispatchShell(id, app: app, review: review, event: event, runShell: runShell)
      }
      return finishMatch(event, false)
    }
    let forwards = match(
      event,
      rawSignature: context.rawSignature,
      physicalFlags: context.physicalFlags,
      isContinuation: isContinuation,
      shortcutOverride: context.shortcutOverride,
    )
    let matchesForward = finishMatch(event, forwards)
    let observe = rebinding.observesForwardedPresses && forwards && matchesForward && context.physicalDown
    if observe, !isContinuation, let app = frontmost() {
      rebinding.observeForwardedPress(
        event,
        bundle: app.bundleIdentifier,
        modeActivation: modeActivation,
        eligible: context.physicalFlags == event.event.flags && isPhysicalPrefixEvent(
          event,
          app: app,
        ),
      )
    }
    if event.type == .keyUp {
      importedSession?.keyUp()
      _ = original.suppressRepeat(.keyUp, isRepeat: false)
    }
    return matchesForward
  }
}
