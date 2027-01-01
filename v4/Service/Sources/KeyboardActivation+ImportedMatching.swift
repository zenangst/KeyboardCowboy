import AppKit
import Configuration
import KeyboardTriggers
import MachPortSystem
import OSLog

extension KeyboardActivation {
  private struct ImportedPress {
    let event: MachPortSystem.InterceptedEvent
    let app: NSRunningApplication
    let signature: KeyboardTriggers.Signature
    let disposition: KeyboardTriggers.Decision.Disposition
    let physicalFlags: CGEventFlags?
    let physical: Bool
    let isContinuation: Bool
  }

  private typealias Disposition = KeyboardTriggers.Decision.Disposition
  func matchImported(
    _ event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication?,
    physical: Bool = false,
    tabDecorated: Bool = false,
    physicalFlags: CGEventFlags? = nil,
    isContinuation: Bool = false,
    signatureOverride: KeyboardTriggers.Signature? = nil,
  ) -> KeyboardTriggers.Decision.Disposition? {
    guard importedSession != nil, binding?.matcher.pendingChordCount == 0,
          let app, originalLayout?.isCurrent == true,
          let physicalSignature = KeyboardTriggers.Signature(
            eventKeyCode: event.logicalKeyCode,
            flags: event.event.flags.rawValue,
          )
    else {
      resetImportedHold()
      return nil
    }

    let signature = signatureOverride ?? physicalSignature
    let wasHeld = importedSession?.hasHeldPrefix == true
    // Owned repeats were consumed upstream. A stray repeat must not seed previousExact.
    if event.isRepeat, isInactiveRepeat(signature, bundle: app.bundleIdentifier) { return .passThrough }
    let mayHold = physical && event.type == .keyDown && importedHoldRoots.contains(signature) && isPhysicalHoldEvent(
      event,
      app: app,
    ) &&
      canBeginGuardedHold(signature, bundle: app.bundleIdentifier)
    let decision = importedSession?.keyDown(
      signature,
      isRepeat: event.isRepeat,
      bundle: app.bundleIdentifier,
      at: startedAt.duration(to: .now),
      mayBeginHold: mayHold,
    )
    if importedSession?.hasHeldPrefix == true {
      importedHoldTarget = (app, event.event.getIntegerValueField(.keyboardEventKeyboardType))
    } else { importedHoldTarget = nil }
    if let decision { replay(decision.replayTaps, to: app) }
    if let decision, decision.match == .partial, decision.disposition == .suppress,
       importedSession?.hasHeldPrefix != true,
       let code = UInt16(exactly: event.keyCode) {
      leader.own(
        keyCode: code,
        keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
        sourcePID: event.event.getIntegerValueField(.eventSourceUnixProcessID),
      )
    }
    guard let decision, case let .exact(id) = decision.match else {
      return decision?.disposition == .suppress ? .suppress : nil
    }
    guard let run = binding?.run else { return decision.disposition }

    matchedForDiagnostics = id
    let press = ImportedPress(event: event, app: app, signature: signature, disposition: decision.disposition,
                              physicalFlags: physicalFlags, physical: physical, isContinuation: isContinuation)
    return dispatchImported(id, press: press, wasHeld: wasHeld, tabDecorated: tabDecorated, run: run)
  }

  private func isInactiveRepeat(_ signature: KeyboardTriggers.Signature, bundle: String?) -> Bool {
    guard importedSession?.hasPendingPrefix != true, let bundle else { return false }

    return inactiveFallbacks.values
      .contains { $0.route.keys.first?.signature == signature && $0.route.matchesScope(bundle) }
  }

  private func dispatchImported(
    _ id: String, press: ImportedPress, wasHeld: Bool, tabDecorated: Bool,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) -> Disposition {
    let event = press.event
    let app = press.app
    let isContinuation = press.isContinuation
    let physicalFlags = press.physicalFlags
    if lastAppIDs.contains(id) {
      guard !isContinuation, let physicalFlags, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
            beginLastApplication(id, event: event, app: app) else { return .passThrough }

      return .suppress
    }
    if let mode = inactiveFallbacks[id]?.mode { return inactivePress(id, mode: mode, press: press) }
    if let mode = requiredModes[id] { return modePress(id, mode: mode, press: press) }
    if isContinuation, guardedStandaloneIDs.contains(id) {
      importedSession?.reset()
      return .passThrough
    }
    if let route = playbackRoutes[id] {
      guard let physicalFlags, beginPlaybackEdges(
        route: route,
        event: event,
        target: app,
        physicalFlags: physicalFlags,
      ) else { return .passThrough }

      return .suppress
    }
    if pinnedWindowIDs.contains(id) { return windowPress(id, press: press) }
    if guardedInputIDs.contains(id) { return guardedPress(id, press: press) }
    return menuPress(id, press: press, wasHeld: wasHeld, tabDecorated: tabDecorated, run: run)
  }

  private func inactivePress(_ id: String, mode: LegacyUserModeState.Key, press: ImportedPress) -> Disposition {
    let event = press.event
    let app = press.app
    let signature = press.signature
    let physicalFlags = press.physicalFlags
    let isContinuation = press.isContinuation
    importedSession?.reset()
    guard !event.isRepeat, !isContinuation, pending == nil, let runInactive,
          let physicalFlags, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
          isPhysicalPrefixEvent(event, app: app), let key = PeekKey(event), let bundle = app.bundleIdentifier,
          let generation = modeActivation?(mode, false) else { return .passThrough }

    if press.disposition == .suppress {
      leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
    } else {
      rebinding.observeInactivePress(key, mode: mode, generation: generation, bundle: bundle)
    }
    enqueue(id, pid: app.processIdentifier) { [weak self] id, _ in
      guard let self, modeActivation?(mode, false) == generation, frontmost() == app,
            originalLayout?.isCurrent == true else { return }

      await runInactive(id, app, generation)
    }
    return press.disposition
  }

  private func modePress(_ id: String, mode: LegacyUserModeState.Key, press: ImportedPress) -> Disposition {
    let event = press.event
    let app = press.app
    let signature = press.signature
    let physicalFlags = press.physicalFlags
    let physical = press.physical
    let isContinuation = press.isContinuation
    // Resolve the owner once. A mode change cancels this press instead of rerouting it.
    importedSession?.reset()
    let override = modeOverrides[id]
    let enabled = override == nil ? !inactiveModeIDs.contains(id) : modeActivation?(mode, true) != nil
    let selected = enabled ? override ?? id : id
    guard !event.isRepeat, !isContinuation, pending == nil, isPhysicalPrefixEvent(event, app: app),
          let activation = modeActivation?(mode, enabled),
          let dispatch = binding?.runMatchedMenu else { return .passThrough }

    if press.disposition == .suppress {
      guard canPost(), let physicalFlags, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
            let key = PeekKey(event) else { return .passThrough }

      leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
    } else if !physical { return .passThrough }
    enqueue(selected, pid: app.processIdentifier) { [weak self] id, _ in
      guard self?.modeActivation?(mode, enabled) == activation else { return }

      await dispatch(id, app)
    }
    return press.disposition
  }

  private func windowPress(_ id: String, press: ImportedPress) -> Disposition {
    let event = press.event
    let app = press.app
    let signature = press.signature
    let physicalFlags = press.physicalFlags
    let isContinuation = press.isContinuation
    if macroIDs.contains(id),
       isContinuation || physicalFlags != event.event.flags || !canPost() { return .passThrough }
    if !event.isRepeat {
      if staticTextIDs.contains(id) { log.notice("Static text shortcut matched") }
      if resizeIDs.contains(id) { log.notice("Resize shortcut matched") }
    }
    guard !event.isRepeat, pending == nil, let run = binding?.runWindow, let physicalFlags,
          Self.trustedModifiers(physicalFlags, mapped: event.event.flags), isPhysicalPrefixEvent(event, app: app),
          hasAccess(), app.launchDate != nil || resizeIDs.contains(id),
          let window = frontWindow(app.processIdentifier), window != 0,
          frontmost() == app else { return .passThrough }

    if let key = PeekKey(event) {
      leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
      if repeatableInputIDs.contains(id) {
        heldRepeats[key] = HeldRepeat(id: id, target: app, flags: signature.workflowSignature.flags, window: window)
      }
    }
    enqueue(id, pid: app.processIdentifier) { id, _ in await run(id, app, window) }
    return press.disposition
  }

  private func guardedPress(_ id: String, press: ImportedPress) -> Disposition {
    let event = press.event
    let app = press.app
    let signature = press.signature
    let physicalFlags = press.physicalFlags
    guard let run = binding?.runMatchedMenu, let physicalFlags,
          Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
          isPhysicalHoldEvent(event, app: app) else { return .passThrough }

    if repeatableInputIDs.contains(id), let key = PeekKey(event) {
      if press.disposition == .suppress {
        leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
      }
      heldRepeats[key] = HeldRepeat(id: id, target: app, flags: signature.workflowSignature.flags, window: nil)
    }
    enqueue(id, pid: app.processIdentifier) { id, _ in await run(id, app) }
    return press.disposition
  }

  private func menuPress(
    _ id: String,
    press: ImportedPress,
    wasHeld: Bool,
    tabDecorated: Bool,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) -> Disposition {
    let event = press.event
    let app = press.app
    let signature = press.signature
    if menuIDs.contains(id), let runMatchedMenu = binding?.runMatchedMenu {
      if guardedStandaloneIDs.contains(id), press.disposition == .suppress, let key = PeekKey(event) {
        leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
      }
      // A shared prefix with no runnable destination can pass through instead of owning the leaf.
      if let owners = menuContinuations[id],
         !isPhysicalPrefixEvent(event, app: app) || !owners.allSatisfy({ canRunSharedDestination($0) }) {
        return .suppress
      }

      enqueue(id, pid: app.processIdentifier) { id, _ in await runMatchedMenu(id, app) }
    } else if wasHeld, importedHoldIDs.contains(id) {
      dispatchHeld(id, to: app, run: run)
    } else if pending == nil {
      heldFocusPending = tabDecorated && heldFocusIDs.contains(id)
      enqueue(id, pid: app.processIdentifier, matching: app, run: run)
    }
    return press.disposition
  }

  func beginLastApplication(
    _ id: String,
    event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication,
  ) -> Bool {
    guard let switchLastApp, !event.isRepeat, event.type == .keyDown, peek == nil, pending == nil,
          hasAccess(), app.launchDate != nil, isPhysicalPrefixEvent(event, app: app),
          let key = PeekKey(event) else { return false }

    peek = Peek(key: key, at: event.event.timestamp, source: app, workflowID: id, switchApp: switchLastApp)
    return true
  }

  func canRunSharedDestination(_ id: String, onUnavailableApplication: ((String) -> Void)? = nil) -> Bool {
    if lastAppIDs.contains(id) { return pending == nil && switchLastApp != nil }
    if sharedShellReviews[id] != nil {
      return pending == nil && canRunShell?() == true && shellBindingRevision?.isCurrent == true
    }
    guard let workflow = sharedDestinations[id] else { return false }

    if playbackRoutes[id] != nil { return pending == nil && canPost() }
    if guardedInputIDs.contains(id) { return pending == nil && canPost() && binding?.runMatchedMenu != nil }
    if menuIDs.contains(id) { return pending == nil && binding?.runMatchedMenu != nil }
    if workflow.importedKeyboardRoute?.generatedKeyboardSequence != nil { return canPost() && pending == nil }
    let available = canOpenSharedDestination(workflow)
    if !available, sharedApplicationOpens[id] != nil { onUnavailableApplication?(id) }
    return available
  }

  private func canOpenSharedDestination(_ workflow: ConfigurationDocument.Workflow) -> Bool {
    if workflow.importedKeyboardRoute?.application != nil { return true }
    if workflow.importedKeyboardRoute?.switchSpaceBundleIdentifier != nil,
       let command = workflow.originalSwitchSpaceApplication { return ServiceRunner.hasSavedApplication(command) }
    if let command = workflow.originalApplicationSequenceOpen { return ServiceRunner.hasSavedApplication(
      command,
      requiresRegisteredURL: false,
    ) }
    if workflow.importedKeyboardRoute?.keys.count == 3 { return workflow.originalFolderOpenDestination != nil }
    return workflow.originalOpenDestination != nil
  }

  func canBeginGuardedHold(_ key: KeyboardTriggers.Signature, bundle: String?) -> Bool {
    guard let bundle,
          let route = guardedHoldRoots[key.workflowSignature]?.first(where: { $0.matchesScope(bundle) })
    else { return true }

    if let previousShellKey,
       route.guardedPrecedingKeys?.contains(where: { $0.signature == previousShellKey }) == true { return false }
    guard let preceding = route.requiredSharedPrecedingKey else { return true }

    return sharedSession?.reservesContinuation(
      preceding.signature,
      followedBy: key,
      bundle: bundle,
      canRunWorkflow: { self.canRunSharedDestination($0) },
    ) == true
  }

  func isPhysicalHoldEvent(_ event: MachPortSystem.InterceptedEvent, app: NSRunningApplication) -> Bool {
    canPost() && isPhysicalPrefixEvent(event, app: app)
  }

  func isPhysicalPrefixEvent(
    _ event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication,
    translatedReturn: Bool = false,
  ) -> Bool {
    guard let key = PeekKey(event), key.code == event.logicalKeyCode || translatedReturn,
          event.event.type == event.type,
          !secureInput(),
          originalLayout?.isCurrent == true, !app.isTerminated else { return false }

    let pid = event.event.getIntegerValueField(.eventTargetUnixProcessID)
    guard pid <= 0 || pid == app.processIdentifier else { return false }

    return importedHoldTarget.map { $0.app == app && $0.keyboardType == key.keyboardType } ?? true
  }

  func resetImportedHold() {
    importedSession?.reset()
    importedHoldTarget = nil
  }
}
