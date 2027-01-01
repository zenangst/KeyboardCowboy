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
  /// Stop workflow matching independently of the remaps file and active tap.
  func stop() {
    clearBinding(replayLeader: true)
    refreshTap()
  }

  func clearBinding(replayLeader: Bool) {
    bindingRecovery?.cancel()
    bindingRecovery = nil
    repeatWorkflowIDs.removeAll()
    pendingReplay = false
    releasePlaybackEdges()
    invalidateHold?()
    cancelDesktopDispatch()
    clearRoutes()
    clearShell()
    heldRoots.removeAll()
    heldQueue.removeAll()
    heldRepeats.removeAll()
    repeatableLeaders.removeAll()
    runningHeldWorkflow = false
    abandonSequence(replay: replayLeader)
    cancelPeek()
    binding = nil
    for observer in peekBoundaries { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    peekBoundaries = []
    if let applicationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver)
      self.applicationObserver = nil
    }
    pending?.cancel()
    pending = nil
  }

  private func clearRoutes() {
    desktopIDs.removeAll()
    lastAppIDs.removeAll()
    switchLastApp = nil
    menuIDs.removeAll()
    guardedInputIDs.removeAll()
    requiredModes.removeAll()
    inactiveModeIDs.removeAll()
    inactiveFallbacks.removeAll()
    runInactive = nil
    modeOverrides.removeAll()
    modeActivation = nil
    pinnedWindowIDs.removeAll()
    resizeIDs.removeAll()
    staticTextIDs.removeAll()
    cancelTextSearch()
    macroIDs.removeAll()
    repeatableInputIDs.removeAll()
    menuContinuations.removeAll()
    guardedHoldRoots.removeAll()
    heldFocusIDs.removeAll()
    original = .init()
    rebinding.replace(with: [:])
    importedSession = nil
    sharedSession = nil
    newWindowIncomingSession = nil
    incomingSession = nil
    guardedStandaloneIDs.removeAll()
    sharedDestinations.removeAll()
    sharedApplicationOpens.removeAll()
    playbackRoutes.removeAll()
    importedHoldRoots.removeAll()
    importedHoldIDs.removeAll()
    originalLayout = nil
  }

  private func clearShell() {
    shellReviews.removeAll()
    sharedShellReviews.removeAll()
    shellPrefix = nil
    for task in reviewedAppleScriptTasks.values { task.cancel() }
    reviewedAppleScriptTasks.removeAll()
    shellBindingRevision = nil
    runShell = nil
    canRunShell = nil
    shellPress = nil
    directPresses = nil
    importedExecutableIDs.removeAll()
    executablePresses = nil
    previousShellKey = nil
    previousShellTarget = nil
    scopedScriptRoots.removeAll()
  }

  func stopTap() {
    bindingRecovery?.cancel()
    bindingRecovery = nil
    tapGeneration &+= 1
    releasePlaybackEdges()
    loseReplacementStream()
    abandonSequence(replay: true)
    cancelPeek()
    tap?.stop()
    tap = nil
  }

  func stopAfterDisruption() {
    RunDiagnostics.active?.record("keyboard disrupted")
    let shouldRestore = !isRemapping && binding != nil
    clearBinding(replayLeader: false)
    leader = .init()
    resetPeek()
    stopTap()
    if shouldRestore { scheduleBindingRecovery() }
  }

  func scheduleBindingRecovery(needsPosting: Bool = false) {
    guard !isRemapping, restoreKeyboardBindings != nil else { return }

    let generation = tapGeneration
    bindingRecovery?.cancel()
    bindingRecovery = Task { [weak self] in
      while true {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        guard let self, !Task.isCancelled, tapGeneration == generation, !isRemapping,
              tap == nil || needsPosting else { return }
        guard sessionActive(), hasAccess(), !secureInput(), !needsPosting || canPost() else { continue }

        bindingRecovery = nil
        restoreKeyboardBindings?()
        return
      }
    }
  }

  func resetPeek() {
    peek?.cancel()
    peek = nil
  }

  /// Cancel effects without forwarding a key-up whose key-down was consumed.
  func cancelPeek() {
    peek?.cancel()
    if peek?.receivedUp == true { peek = nil }
  }

  func drainExpiredLeader() {
    guard let leaderDeadline, sequenceNow() >= leaderDeadline else { return }

    abandonSequence(replay: hasAccess())
  }

  func abandonSequence(replay shouldReplay: Bool) {
    sharedShellTarget = nil
    sharedSession?.reset()
    newWindowIncomingSession?.reset()
    incomingSession?.reset()
    shellPrefix = nil
    resetImportedHold()
    leaderTimeout?.cancel()
    leaderTimeout = nil
    leaderDeadline = nil
    let unused = leader.takePrefix()
    if shouldReplay { replay(unused, to: leaderTarget) }
    leaderTarget = nil
    pressedLeader = nil
    binding?.matcher.reset()
  }

  func replay(_ signatures: [KeyboardTriggers.Signature], to target: NSRunningApplication?) {
    guard !signatures.isEmpty else { return }

    var posted = 0
    defer { RunDiagnostics.active?.record("leader replay posted=\(posted) requested=\(signatures.count)") }
    guard let target, let launchDate = target.launchDate, !target.isTerminated,
          frontmost() == target, canPost(), !secureInput() else { return }

    do {
      let pairs = try signatures.map { signature in
        let flags = CGEventFlags(rawValue: signature.flags)
        return try (
          replayPoster.createEvent(keyCode: signature.keyCode, action: .down, flags: flags),
          replayPoster.createEvent(keyCode: signature.keyCode, action: .up, flags: flags),
        )
      }
      for (down, up) in pairs {
        guard frontmost() == target, target.launchDate == launchDate else { return }

        postReplay(down, target.processIdentifier)
        postReplay(up, target.processIdentifier)
        posted += 1
      }
    } catch {
      log.error("Could not prepare unused leader key pairs for replay")
    }
  }

  func dispatchHeld(
    _ id: String,
    to target: NSRunningApplication,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) {
    if pending != nil {
      heldQueue.append((id, target))
    } else {
      runningHeldWorkflow = true
      enqueue(id, pid: target.processIdentifier, matching: target, run: run)
    }
  }

  func cancelTextSearch() {
    textSearch?.cancel()
    textSearch = nil
  }

  /// An interruption may end before the main actor runs the task, even while the tap drains.
  func invalidateQueuedDispatch() {
    dispatchGeneration &+= 1
    // A replay may already be awaiting fresh focus when the input session ends.
    if pendingReplay {
      pending?.cancel()
      pending = nil
      pendingReplay = false
    }
  }

  func enqueue(
    _ id: String,
    pid: pid_t,
    matching app: NSRunningApplication? = nil,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) {
    cancelTextSearch()
    let generation = dispatchGeneration
    // AX IPC can outlive cancellation. It must not own the keyboard's pending slot.
    if staticTextIDs.contains(id) {
      textSearch = Task { [weak self] in
        guard let self, generation == dispatchGeneration, !Task.isCancelled, checkPermissions(),
              !secureInput() else { return }

        await run(id, pid)
        if !Task.isCancelled { textSearch = nil }
      }
      return
    }
    desktopPending = desktopIDs.contains(id)
    pendingReplay = repeatWorkflowIDs.contains(id)
    heldFocusPending = heldFocusPending && heldFocusIDs.contains(id)
    pending = Task { [weak self, launchDate = app?.launchDate] in
      defer {
        if !Task.isCancelled {
          self?.pending = nil
          self?.pendingReplay = false
          self?.directPresses = nil
          self?.executablePresses = nil
          self?.runningHeldWorkflow = false
          self?.heldQueue.removeAll()
          self?.desktopPending = false
          self?.heldFocusPending = false
          self?.nextDesktops.removeAll()
        }
      }
      guard let self, generation == dispatchGeneration, !Task.isCancelled, checkPermissions(),
            !secureInput() else { return }

      // PID-only callbacks must not retarget a replacement process while waiting for the main actor.
      if let app {
        guard !app.isTerminated, let current = frontmost(), current == app,
              current.launchDate == launchDate else { return }
      }
      await run(id, pid)
      await drainQueue(generation, run: run)
    }
  }

  private func drainQueue(_ generation: UInt64, run: @MainActor (String, pid_t) async -> Void) async {
    while generation == dispatchGeneration, !Task.isCancelled, !heldQueue.isEmpty {
      let next = heldQueue.removeFirst()
      guard frontmost() == next.target, !secureInput(), checkPermissions() else { continue }

      await run(next.id, next.target.processIdentifier)
    }
    while generation == dispatchGeneration, !Task.isCancelled, !nextDesktops.isEmpty {
      guard !secureInput(), checkPermissions(), let app = frontmost() else { break }

      await run(nextDesktops.removeFirst(), app.processIdentifier)
    }
  }

  func cancelDesktopDispatch() {
    guard desktopPending || heldFocusPending else { return }

    pending?.cancel()
    pending = nil
    desktopPending = false
    heldFocusPending = false
    nextDesktops.removeAll()
  }

  func checkPermissions() -> Bool {
    guard hasAccess() else {
      let remapDisruption = remapDisruption
      stopAfterDisruption()
      remapDisruption?(.userInput)
      log.info("Keyboard activation inactive: Input Monitoring or Accessibility permission is missing.")
      RunDiagnostics.active?.record("keyboard permissionMissing")
      return false
    }

    return true
  }
}
