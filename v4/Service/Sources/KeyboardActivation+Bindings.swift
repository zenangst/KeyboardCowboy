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
  struct Binding {
    var matcher: MatchingSession
    let intercepts: Bool
    let peeks: [String: Command.Application]
    let pressPeek: Peek.Press
    let releasePeek: Peek.Release
    let run: @MainActor (String, pid_t) async -> Void
    let runMatchedMenu: (@MainActor (String, NSRunningApplication) async -> Void)?
    let runWindow: (@MainActor (String, NSRunningApplication, CGWindowID) async -> Void)?
  }

  struct ShellTarget {
    let app: NSRunningApplication
    let keyboardType: Int64
    let window: CGWindowID?
  }

  struct DirectPresses {
    let id: String
    let app: NSRunningApplication
    var queued = 0
  }

  struct HeldRepeat {
    let id: String
    let target: NSRunningApplication
    let flags: UInt64
    let window: CGWindowID?
  }

  typealias ApprovedRoutes = [String: ConfigurationFile.ImportedKeyboardRoute]
  typealias ModeActivation = (LegacyUserModeState.Key, Bool) -> UUID?
  typealias RunInactive = @MainActor (String, NSRunningApplication, UUID) async -> Void
  static func sharedShellRule(
    _ rule: KeyboardTriggers.Rule,
    binding: ConfigurationFile.ImportedKeyboardRoute,
    requiresOwner: Bool = false,
  ) -> KeyboardTriggers.Rule {
    guard !rule.isAvailable, binding.claimsSharedPrefix == true,
          rule.holdDuration == binding.prefixHoldMilliseconds.map({ .milliseconds($0) }),
          rule.allowedBundleIdentifiers == Set(binding.allowedBundles),
          rule.disallowedBundleIdentifiers == Set(binding.excludedBundleIdentifiers ?? []),
          rule.signature == binding.keys.first?.signature,
          rule.continuation == binding.keys.dropFirst().map(\.signature) else { return rule }

    return .init(
      workflowID: rule.workflowID,
      signature: rule.signature,
      allowedBundleIdentifiers: rule.allowedBundleIdentifiers,
      disallowedBundleIdentifiers: rule.disallowedBundleIdentifiers,
      continuation: rule.continuation,
      allowRepeat: false,
      holdDuration: rule.holdDuration,
      requiresOwnedPrefix: requiresOwner || !rule.allowedBundleIdentifiers.isEmpty,
    )
  }

  func replace(
    from document: ConfigurationDocument?, activeModeID: String?,
    shellLocation: ConfigurationLocation? = nil,
    allowAppleScript: Bool = true,
    canRunShell: (() -> Bool)? = nil,
    runShell: (@MainActor (String, pid_t, InlineShellApproval.Review) async -> Void)? = nil,
    pressPeek: @escaping Peek.Press, releasePeek: @escaping Peek.Release,
    switchLastApp: Peek.LastApplication? = nil,
    run: @escaping @MainActor (String, pid_t) async -> Void,
    runMatchedMenu: (@MainActor (String, NSRunningApplication) async -> Void)? = nil,
    runWindow: (@MainActor (String, NSRunningApplication, CGWindowID) async -> Void)? = nil,
    modeActivation: ((LegacyUserModeState.Key, Bool) -> UUID?)? = nil,
    runInactive: (@MainActor (String, NSRunningApplication, UUID) async -> Void)? = nil,
  ) {
    clearBinding(replayLeader: true)
    var retryWhenAuthorized = false
    var needsPosting = false
    defer {
      refreshTap()
      if bindingRecovery == nil, retryWhenAuthorized || needsPosting {
        scheduleBindingRecovery(needsPosting: needsPosting && !retryWhenAuthorized)
      }
    }
    guard let file = document?.file, !file.requiresActivationReview else { return }

    let routes = file.keyboardActivations(activeModeID: activeModeID)
    for workflow in file.configurations.lazy.flatMap(\.groups).flatMap(\.workflows) where workflow.commands.count == 1 {
      if case .repeatLastWorkflow = workflow.commands[0].content { repeatWorkflowIDs.insert(workflow.id) }
    }
    if let document, let location = shellLocation, location.isDefault, let runShell {
      installShell(
        document, location: location, allowAppleScript: allowAppleScript, canRunShell: canRunShell, runShell: runShell,
      )
    }
    let canReplay = canPost()
    let configuredSequences = file.keyboardSequenceActivations()
    let sequences = configuredSequences.filter { !$0.sequence.consumesInput || canReplay }
    needsPosting = sequences.count != configuredSequences.count
    guard !routes.isEmpty || !sequences.isEmpty || file.hasImportedKeyboardRoutes || !shellReviews.isEmpty
    else { return }

    let standalone = !isRemapping
    guard checkPermissions() else {
      retryWhenAuthorized = standalone
      return
    }

    let callbacks = ImportCallbacks(
      modeActivation: modeActivation, runInactive: runInactive, switchLastApp: switchLastApp,
      allowAppleScript: allowAppleScript,
    )
    let importedLeaders = loadRoutes(
      file, routes: routes, callbacks: callbacks, canReplay: canReplay, needsPosting: &needsPosting,
    )
    let allRules = singleRules(routes) + sequenceRules(sequences) + importedLeaders
    let peeks = Dictionary(uniqueKeysWithValues: routes.compactMap { route in
      route.peek.map { (route.workflowID, $0) }
    })
    let intercepts = !shellReviews.isEmpty || rebinding
      .isInstalled || importedSession != nil || sharedSession != nil || !original.routes.isEmpty || allRules
      .contains { !$0.passthrough }
    binding = Binding(matcher: MatchingSession(rules: allRules), intercepts: intercepts, peeks: peeks,
                      pressPeek: pressPeek, releasePeek: releasePeek, run: run, runMatchedMenu: runMatchedMenu,
                      runWindow: runWindow)
    observeFocus(hasSequences: !sequences.isEmpty, hasPeeks: !peeks.isEmpty)
  }

  private func loadRoutes(
    _ file: ConfigurationFile, routes: [ConfigurationFile.KeyboardActivation], callbacks: ImportCallbacks,
    canReplay: Bool, needsPosting: inout Bool,
  ) -> [KeyboardTriggers.Rule] {
    let usesLayout = routes.contains { $0.originalKey != nil } || file.hasImportedKeyboardRoutes
    if usesLayout, let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() {
      originalLayout = layout
      let importedLeaders = installImported(
        file,
        layout: layout,
        callbacks: callbacks,
        canReplay: canReplay,
        needsPosting: &needsPosting,
      )
      original.routes = routes.compactMap { route in
        guard let key = route.originalKey, layout.keyCode(for: key) == Int(route.chord.keyCode) else { return nil }

        return OriginalBinding(id: route.workflowID, code: route.chord.keyCode, bundle: route.chord.bundleIdentifier)
      }
      return importedLeaders
    }
    return []
  }

  private func installShell(
    _ document: ConfigurationDocument, location: ConfigurationLocation, allowAppleScript: Bool,
    canRunShell: (() -> Bool)?,
    runShell: @escaping @MainActor (String, pid_t, InlineShellApproval.Review) async -> Void,
  ) {
    guard let revision = ShellBindingRevision(files: [
      location.url,
      InlineShellApproval.keyboardApprovalURL(at: location),
    ]),
      let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return }

    for (id, review) in InlineShellApproval.approvedKeyboardReviews(
      in: document, at: location, allowAppleScript: allowAppleScript,
    ) {
      if let prefixes = review.binding?.scopedScriptPrefixes {
        scopedScriptRoots.formUnion(prefixes.values.map(\.signature))
      }
      if review.binding?.claimsSharedPrefix == true {
        sharedShellReviews[id] = review
      } else if let key = review.binding?.keys.first { shellReviews[key.signature, default: []].append((id, review)) }
    }
    originalLayout = layout
    shellBindingRevision = revision
    self.canRunShell = canRunShell
    self.runShell = runShell
  }

  private func singleRules(_ routes: [ConfigurationFile.KeyboardActivation]) -> [KeyboardTriggers.Rule] {
    let singleRoutes = routes.filter { $0.originalKey == nil }.map { route in
      let signature = KeyboardTriggers.Signature(keyCode: route.chord.keyCode, workflowModifiers: route.chord.modifiers)
      return (route, CGEventFlags(rawValue: signature.flags))
    }
    func rule(for route: ConfigurationFile.KeyboardActivation, flags: CGEventFlags) -> KeyboardTriggers.Rule {
      KeyboardTriggers.Rule(
        workflowID: route.workflowID,
        signature: .init(keyCode: route.chord.keyCode, flags: flags.rawValue),
        allowedBundleIdentifiers: route.chord.bundleIdentifier.map { [$0] } ?? [],
        disallowedBundleIdentifiers: route.excludedBundleIdentifiers,
        passthrough: route.chord.consumesInput != true, allowRepeat: false,
      )
    }
    // Preserve the legacy ignored Fn flag, but prefer an exact Fn chord in the same scope.
    let fnAliases = singleRoutes.filter { $0.0.peek == nil && !$0.1.contains(.maskSecondaryFn) }.map { route, flags in
      rule(for: route, flags: flags.union(.maskSecondaryFn))
    }
    return fnAliases + singleRoutes.map { rule(for: $0.0, flags: $0.1) }
  }

  private func sequenceRules(_ sequences: [ConfigurationFile.KeyboardSequenceActivation]) -> [KeyboardTriggers.Rule] {
    sequences.compactMap { route -> KeyboardTriggers.Rule? in
      let signatures = route.sequence.chords.map { KeyboardTriggers.Signature(
        keyCode: $0.keyCode,
        workflowModifiers: $0.modifiers,
      ) }
      guard let first = signatures.first else { return nil }

      if route.sequence.heldLeader == true { heldRoots.insert(first) }
      if route.sequence.allowRepeat == true { repeatableLeaders.insert(route.workflowID) }
      return KeyboardTriggers.Rule(
        workflowID: route.workflowID, signature: first,
        allowedBundleIdentifiers: route.sequence.bundleIdentifier.map { [$0] } ?? [],
        disallowedBundleIdentifiers: route.excludedBundleIdentifiers,
        continuation: Array(signatures.dropFirst()),
        passthrough: !route.sequence.consumesInput, allowRepeat: false,
        holdDuration: route.sequence.minimumHoldMilliseconds.map { .milliseconds($0) },
        leaderKey: route.sequence.heldLeader == true,
      )
    }
  }

  private func observeFocus(hasSequences: Bool, hasPeeks: Bool) {
    let followsFocus = hasSequences || hasPeeks || importedSession != nil || sharedSession != nil
    if followsFocus || rebinding.isInstalled || !shellReviews.isEmpty {
      applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
      ) { [weak self] notification in
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated {
          self?.shellPrefix = nil
          self?.directPresses = nil
          self?.sharedShellTarget = nil
          if self?.binding?.matcher.retainsAcrossFocus == true || self?.sharedSession?.retainsAcrossFocus == true {
            self?.resetImportedHold()
          } else { self?.abandonSequence(replay: false) }
          self?.heldQueue.removeAll()
          self?.heldRepeats.removeAll()
          self?.releasePlaybackEdges()
          self?.rebinding.cancelRepeat()
          self?.peek?.applicationActivated(app)
        }
      }
    }
    if hasPeeks || !lastAppIDs.isEmpty {
      peekBoundaries = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map { name in
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.resetPeek() }
        }
      }
    }
  }
}
