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
  func observe(_ url: URL, reload: @escaping @MainActor () async -> Void) throws -> Task<Void, Never> {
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

  static var v3IsRunning: Bool {
    hasRunningV3 { id in
      NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
    }
  }

  static func hasRunningV3(_ isRunning: (String) -> Bool) -> Bool {
    v3BundleIDs.contains(where: isRunning)
  }

  func observeBoundaries() {
    guard boundaries.isEmpty else { return }

    let names = [
      NSWorkspace.willSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.didWakeNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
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
      .new,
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
    do { try installDualRoleRules([]) } catch {
      status = "Could not release a held modifier"
    }
    finishOrDrain()
    guard keyboard.isRemappingTapEnabled, awaitsSuppressedRelease else {
      stopTap()
      return false
    }

    quitReply = reply
    quitTimeout = Task { [weak self, clock] in
      do { try await clock.sleep(for: .seconds(5)) } catch { return }
      self?.finishQuit()
    }
    return true
  }

  func finishQuit() {
    guard let reply = quitReply else { return }

    quitReply = nil
    quitTimeout?.cancel()
    quitTimeout = nil
    stopTap()
    reply()
  }

  func stopObserving() {
    recovery?.cancel()
    recovery = nil
    watchedURL = nil
    cancelTabHold("Tab hold is off")
    watch?.cancel()
    watch = nil
    snapshot = nil
  }

  func removeBoundaryObservers() {
    sleeping = false
    inactive = false
    for observer in boundaries { host.notifications.removeObserver(observer) }
    boundaries = []
    runningApplications?.invalidate()
    runningApplications = nil
  }

  @concurrent static func load(from url: URL) async throws -> Store.Snapshot {
    try Store.load(from: url)
  }

  var sessionReady: Bool { !sleeping && !inactive && host.sessionActive() }

  func scheduleRecovery() {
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

        let hasActiveRule = snapshot.document.workflowHold?.isEnabled == true
          || ModifierRemapInput.supportedRule(in: snapshot.document) != nil
          || !snapshot.document.enabledDualRoleRules.isEmpty
        if !keyboard.isRemappingTapEnabled, hasActiveRule {
          escapeSuspended = true
          continue
        }
        return
      }
    }
  }

  func reload(from url: URL) async {
    let latest: Store.Snapshot
    do {
      latest = try await Self.load(from: url)
    } catch {
      guard !Task.isCancelled, !escapeSuspended else { return }

      snapshot = nil
      applyWorkflowHold(nil)
      do {
        try installDualRoleRules([])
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

    var previous = snapshot?.document
    previous?.typingProtectionEnabled = latest.document.typingProtectionEnabled
    if previous != latest.document { cancelIdleLetter() }
    snapshot = latest
    applyWorkflowHold(latest.document.workflowHold)
    guard !escapeSuspended else { return }

    let rule = applyModifierRemaps(from: latest.document)
    let canRefreshBindings = keyboard.isRemappingTapEnabled
      || (rule == nil && latest.document.workflowHold?.isEnabled != true
        && latest.document.enabledDualRoleRules.isEmpty)
    if needsBindingRefresh, sessionReady, activationBlocker == nil, canRefreshBindings {
      needsBindingRefresh = false
      restoreKeyboardBindings?()
    }
  }

  private func applyModifierRemaps(from document: ModifierRemapping.Document) -> ModifierRemapping.Rule? {
    let rule = ModifierRemapInput.supportedRule(in: document)
    do {
      try installDualRoleRules(document.enabledDualRoleRules, typingProtectionEnabled: document.typingProtectionEnabled)
      try replace(with: rule)
      if rule == nil, document.workflowHold?.isEnabled == true {
        status = workflowHoldStatus
      } else if rule == nil, document.enabledDualRoleRules.isEmpty {
        status = document.mapping?.isEnabled == true
          ? "Only Escape tap / Left Control hold is supported"
          : "Save an enabled Escape tap / Left Control hold remap in the editor"
      } else if rule == nil {
        status = "Dual-role remaps are active"
      }
    } catch {
      pauseAndDrain("Could not apply the saved modifier remap")
    }
    return rule
  }
}
