import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import HostInput
import KeyboardTriggers
import KeyCodeSystem
import MachPortSystem
import OSLog

extension KeyboardActivation {
  func matchShared(_ event: Input, commitMiss: Bool, context: EventContext) -> Bool {
    guard var session = sharedSession, event.event.type == .keyDown, !event.isRepeat else { return false }

    // Tab-as-Fn decorates Return as keypad Enter. Match the physical continuation without changing forwarded events.
    let translatedReturn = session.pendingChordCount > 0 && event.keyCode == kVK_Return &&
      event.logicalKeyCode == kVK_ANSI_KeypadEnter && event.event.flags == context.physicalFlags.union([
        .maskSecondaryFn,
        .maskNumericPad,
      ])
    let flags = translatedReturn ? context.physicalFlags.union(.maskSecondaryFn) : event.event.flags
    guard !context.forwardsContinuation(), !context.requiresRemapping || isRemapping,
          let app = frontmost(), isPhysicalPrefixEvent(event, app: app, translatedReturn: translatedReturn),
          hasAccess(),
          Self.trustedModifiers(context.physicalFlags, mapped: flags),
          pending == nil || session.retainsAcrossFocus, peek == nil, importedSession?.hasPendingPrefix != true,
          binding?.matcher.pendingChordCount == 0,
          let signature = KeyboardTriggers.Signature(eventKeyCode: event.keyCode, flags: flags.rawValue)
    else {
      if commitMiss {
        sharedSession?.reset()
        newWindowIncomingSession?.reset()
      }
      return false
    }

    let now = startedAt.duration(to: .now)
    let keyboardType = event.event.getIntegerValueField(.keyboardEventKeyboardType)
    let target = SharedPress(
      now: now,
      keyboardType: keyboardType,
      incomingWindow: context.incomingTarget?.window,
      app: app,
      signature: signature,
      translatedReturn: translatedReturn,
      commitMiss: commitMiss,
    )
    return receiveShared(event, press: target, context: context, session: &session)
  }

  private struct SharedPress {
    let now: Duration
    let keyboardType: Int64
    let incomingWindow: CGWindowID?
    let app: NSRunningApplication
    let signature: KeyboardTriggers.Signature
    let translatedReturn: Bool
    let commitMiss: Bool
  }

  private func receiveShared(
    _ event: Input, press: SharedPress, context: EventContext, session: inout KeyboardTriggers.SequenceSession,
  ) -> Bool {
    let app = press.app
    let signature = press.signature
    let commitMiss = press.commitMiss
    let now = press.now
    let keyboardType = press.keyboardType
    let sameTarget = context.incomingTarget?.app == app && context.incomingTarget?.app.isTerminated == false && context
      .incomingTarget?
      .keyboardType == keyboardType
    if session.heldPrefixSignature != nil, !sameTarget || !canPost() { session.reset() }
    var isIncomingWindowKey = false
    if commitMiss, case .exact = newWindowIncomingSession?.receive(
      signature,
      at: now,
      frontmostBundleIdentifier: app.bundleIdentifier,
    ) { isIncomingWindowKey = true }
    var buttonWindow: CGWindowID?
    var unavailable: String?
    let decision = session
      .receiveDecision(signature, at: now, frontmostBundleIdentifier: app.bundleIdentifier) { [self] id in
        canRunShared(id, app: app, buttonWindow: &buttonWindow) { unavailable = $0 }
      }
    if press.translatedReturn {
      guard case let .exact(id) = decision.match,
            sharedDestinations[id]?.importedKeyboardRoute?.sharedOpenNotification != nil
      else {
        sharedSession?.reset()
        return false
      }
    }
    if isIncomingWindowKey, decision.match == .partial, session.pendingChordCount == 1 {
      // An unavailable incoming path must not restart at the new-window root.
      sharedSession?.reset()
      return false
    }
    guard decision.disposition == .suppress else {
      if commitMiss { sharedSession = session }
      return false
    }

    sharedSession = session
    if sameTarget { replay(decision.replayTaps, to: app) }
    retainSharedTarget(press, session: session, decision: decision, window: &buttonWindow,
                       target: (sameTarget, context.incomingTarget))
    // Only a blocked leaf of an owned path uses the failed check as its winning rule.
    defer {
      if decision.match == .unavailable, sameTarget, pending == nil,
         let unavailable, let command = sharedApplicationOpens[unavailable] {
        reportApplicationFailure?(unavailable, command)
      }
    }
    return completeShared(event, press: press, decision: decision, context: context, target: (sameTarget, buttonWindow))
  }

  private func canRunShared(
    _ id: String, app: NSRunningApplication, buttonWindow: inout CGWindowID?,
    onUnavailableApplication: @escaping (String) -> Void,
  ) -> Bool {
    guard pinnedWindowIDs.contains(id) else {
      return canRunSharedDestination(id, onUnavailableApplication: onUnavailableApplication)
    }
    guard pending == nil, binding?.runWindow != nil, let route = sharedDestinations[id]?.importedKeyboardRoute,
          app.launchDate != nil || route.reviewedTidy != nil,
          let bundle = app.bundleIdentifier, route.matchesScope(bundle) else { return false }

    if buttonWindow == nil { buttonWindow = frontWindow(app.processIdentifier) ?? 0 }
    return buttonWindow != 0 && frontmost() == app
  }

  private func retainSharedTarget(
    _ press: SharedPress, session: KeyboardTriggers.SequenceSession, decision: KeyboardTriggers.Decision,
    window buttonWindow: inout CGWindowID?, target: (Bool, ShellTarget?),
  ) {
    let (sameTarget, incomingTarget) = target
    let app = press.app
    let signature = press.signature
    // Owned-only tab leaves are skipped by the matcher's partial availability check.
    let first = decision.match == .partial && session.pendingChordCount == 1
    if first, buttonWindow == nil, let bundle = app.bundleIdentifier, pinsTab(signature, bundle: bundle) {
      buttonWindow = frontWindow(app.processIdentifier)
    }
    let retains = decision.match == .partial || session.heldPrefixSignature != nil
    if retains, session.pendingChordCount == 1 || sameTarget {
      let window = decision.match == .partial ? buttonWindow : incomingTarget?.window
      sharedShellTarget = ShellTarget(app: app, keyboardType: press.keyboardType, window: window)
    }
  }

  private func pinsTab(_ signature: KeyboardTriggers.Signature, bundle: String) -> Bool {
    pinnedWindowIDs.contains { id in
      guard let route = sharedDestinations[id]?.importedKeyboardRoute,
            route.sheetHandoff?.tabTitle != nil else { return false }

      return route.keys.first?.signature == signature && route.matchesScope(bundle)
    }
  }

  private func completeShared(
    _ event: Input, press: SharedPress, decision: KeyboardTriggers.Decision, context: EventContext,
    target: (Bool, CGWindowID?),
  ) -> Bool {
    let (sameTarget, buttonWindow) = target
    let app = press.app
    let signature = press.signature
    let keyboardType = press.keyboardType
    if case let .exact(id) = decision.match { matchedForDiagnostics = id }
    if case let .exact(id) = decision.match, let route = playbackRoutes[id], sameTarget,
       beginPlaybackEdges(route: route, event: event, target: app, physicalFlags: context.physicalFlags) { return true }

    if case let .exact(id) = decision.match, lastAppIDs.contains(id), sameTarget,
       beginLastApplication(id, event: event, app: app) { return true }
    leader.own(keyCode: signature.keyCode, keyboardType: keyboardType, sourcePID: 0)
    if case let .exact(id) = decision.match, let run = binding?.run {
      if lastAppIDs.contains(id) { return true }
      if playbackRoutes[id] != nil { return true }
      return dispatchShared(id, event: event, press: press, target: (sameTarget, buttonWindow), run: run)
    }
    return true
  }

  private func dispatchShared(
    _ id: String, event: Input, press: SharedPress, target: (Bool, CGWindowID?),
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) -> Bool {
    let (sameTarget, buttonWindow) = target
    let app = press.app
    if pinnedWindowIDs.contains(id) {
      // Tidy cannot arm its prefix. Its display anchor is the focused window at completion.
      let tidy = sharedDestinations[id]?.importedKeyboardRoute?.reviewedTidy != nil
      guard sameTarget, let window = tidy ? buttonWindow : press.incomingWindow, window != 0,
            window == buttonWindow,
            let runWindow = binding?.runWindow else { return true }

      enqueue(id, pid: app.processIdentifier) { id, _ in await runWindow(id, app, window) }
    } else if let review = sharedShellReviews[id] {
      guard sameTarget, let runShell, let bundle = app.bundleIdentifier,
            review.binding?.matchesScope(bundle) == true else { return true }

      enqueue(
        id, pid: app.processIdentifier, matching: app,
      ) { [revision = shellBindingRevision, layout = originalLayout] id, pid in
        guard revision?.isCurrent == true, layout?.isCurrent == true,
              !review.requiresPinnedKeyboardTarget || app.launchDate != nil
        else { return }

        await runShell(id, pid, review, nil)
      }
    } else {
      return dispatchSharedInput(id, event: event, press: press, sameTarget: sameTarget, run: run)
    }
    return true
  }

  private func dispatchSharedInput(
    _ id: String, event: Input, press: SharedPress, sameTarget: Bool,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) -> Bool {
    let app = press.app
    let signature = press.signature
    if menuIDs.contains(id) || guardedInputIDs.contains(id), let runMatchedMenu = binding?.runMatchedMenu {
      if guardedInputIDs.contains(id), !sameTarget { return true }
      if repeatableInputIDs.contains(id), let key = PeekKey(event) {
        heldRepeats[key] = HeldRepeat(id: id, target: app, flags: signature.workflowSignature.flags, window: nil)
      }
      enqueue(id, pid: app.processIdentifier) { id, _ in await runMatchedMenu(id, app) }
    } else if let route = sharedDestinations[id]?.importedKeyboardRoute, route.generatedKeyboardSequence != nil {
      if route.dispatchesRepeat == true, let key = PeekKey(event) {
        heldRepeats[key] = HeldRepeat(id: id, target: app, flags: signature.workflowSignature.flags, window: nil)
      }
      enqueue(id, pid: app.processIdentifier) { [weak self] id, pid in
        guard let self, frontmost() == app, !app.isTerminated else { return }

        await run(id, pid)
      }
    } else if pending != nil {
      heldQueue.append((id, app))
    } else { enqueue(id, pid: app.processIdentifier, matching: app, run: run) }
    return true
  }
}
