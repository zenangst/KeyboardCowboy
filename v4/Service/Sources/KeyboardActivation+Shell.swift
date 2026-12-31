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
  enum ShellMatch {
    case consume
    case run(String, NSRunningApplication, InlineShellApproval.Review)
    case executable(ExecutablePress)
  }

  struct ExecutablePress {
    let id: String
    let target: ServiceRunner.RunState.Target
    let review: InlineShellApproval.Review
  }

  static func trustedModifiers(_ physical: CGEventFlags, mapped: CGEventFlags) -> Bool {
    if mapped == physical || mapped == physical.union(.maskSecondaryFn) { return true }
    guard let control = ModifierRemapInput.control.replacingPressedState(in: physical, with: true) else { return false }

    return mapped == control || mapped == control.union(.maskSecondaryFn)
  }

  func shellMatch(
    _ event: MachPortSystem.InterceptedEvent,
    physicalFlags: CGEventFlags,
    prefix: ShellPrefix?,
    isContinuation: Bool,
  ) -> ShellMatch? {
    guard !shellReviews.isEmpty, event.type == .keyDown, event.logicalKeyCode == event.keyCode,
          Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
          let signature = KeyboardTriggers.Signature(eventKeyCode: event.keyCode, flags: event.event.flags.rawValue),
          let reviews = shellReviews[prefix?.key ?? signature], let physical = PeekKey(event),
          binding?.matcher.pendingChordCount == 0, importedSession?.hasPendingPrefix != true, peek == nil,
          let app = frontmost(), !app.isTerminated, let bundle = app.bundleIdentifier else { return nil }

    let target = event.event.getIntegerValueField(.eventTargetUnixProcessID)
    guard target <= 0 || target == app.processIdentifier,
          !secureInput(), hasAccess(), originalLayout?.isCurrent == true,
          shellBindingRevision?.isCurrent == true else { return nil }

    let matches = reviews.filter { $0.1.binding?.matchesScope(bundle) == true }
    if matches.first?.1.requiresPinnedKeyboardTarget == true {
      guard !isContinuation, physicalFlags == event.event.flags, isPhysicalPrefixEvent(event, app: app),
            app.launchDate != nil else { return nil }
    }
    if let prefix {
      guard prefix.app == app, prefix.keyboardType == physical.keyboardType,
            matches.first?.1.reservedLeaves.contains(where: { $0.signature == signature }) == true else { return nil }

      leader.own(keyCode: signature.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
      guard pending == nil, canRunShell?() == true,
            let (id, review) = matches.first(where: { $0.1.binding?.keys.last?.signature == signature })
      else { return .consume }

      return .run(id, app, review)
    }
    if let (id, review) = matches.first, importedExecutableIDs.contains(id) {
      guard matches.count == 1, !isContinuation, isPhysicalPrefixEvent(event, app: app),
            let route = review.binding, !blockedByPrefix(route, app: app, bundle: bundle),
            pending == nil ? canRunShell?() == true : executablePresses != nil else { return nil }

      leader.own(keyCode: signature.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
      return .executable(.init(id: id, target: .init(application: app), review: review))
    }
    return shellPress(matches, app: app, bundle: bundle, signature: signature, physical: physical)
  }

  func shellPress(
    _ matches: [(String, InlineShellApproval.Review)], app: NSRunningApplication, bundle: String,
    signature: KeyboardTriggers.Signature, physical: PeekKey,
  ) -> ShellMatch? {
    guard let (id, review) = matches.first, let route = review.binding else { return nil }

    if review.requiresPinnedKeyboardTarget, route.keys.count == 1 {
      guard matches.count == 1, pending == nil, canRunShell?() == true else { return nil }

      leader.own(keyCode: signature.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
      return .run(id, app, review)
    }
    if review.copyHandoff != nil, !canPost() { return nil }

    if blockedByPrefix(route, app: app, bundle: bundle) { return nil }
    if pending != nil, matches.count == 1, directPresses?.id == id, directPresses?.app == app {
      // Distinct taps may arrive before the previous serial process has exited.
      if let queued = directPresses?.queued, queued < 16 {
        directPresses?.queued += 1
        RunDiagnostics.active?.record("physical press queued", workflow: id)
      }
      shellPress = physical
      return .consume
    }
    guard review.isKeyboardAppleScript || (pending == nil && canRunShell?() == true) else { return nil }

    if route.keys.count == 2 {
      shellPrefix = .init(key: signature, app: app, keyboardType: physical.keyboardType, started: .now)
      leader.own(keyCode: signature.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
      return .consume
    }
    guard matches.count == 1 else { return nil }

    return .run(id, app, review)
  }

  private func blockedByPrefix(
    _ route: ConfigurationFile.ImportedKeyboardRoute, app: NSRunningApplication, bundle: String,
  ) -> Bool {
    if let previousShellKey,
       route.guardedPrecedingKeys?.contains(where: { $0.signature == previousShellKey }) == true { return true }
    if let prefix = route.scopedScriptPrefixes?[bundle], previousShellKey == prefix.signature,
       let previousShellTarget, previousShellTarget.app == app,
       previousShellTarget.time.duration(to: .now) < Self.sequenceTimeout { return true }
    return false
  }

  typealias RunShell = @MainActor (
    String, pid_t, InlineShellApproval.Review, NSRunningApplication?,
  ) async -> Void

  func dispatchExecutable(_ press: ExecutablePress, runShell: @escaping RunShell) {
    matchedForDiagnostics = press.id
    if let count = executablePresses?.count {
      // shortcut: consume overflow beyond 16 waiting taps; revisit if bursts need a larger buffer.
      if count < 16 { executablePresses?.append(press) }
      return
    }
    executablePresses = [press]
    let generation = dispatchGeneration
    // Validate each tap separately: an earlier executable can change the frontmost app.
    enqueue(press.id, pid: press.target.application.processIdentifier) { [weak self] _, _ in
      await self?.drainExecutablePresses(generation, runShell: runShell)
    }
  }

  private func drainExecutablePresses(_ generation: UInt64, runShell: RunShell) async {
    while executablePresses?.isEmpty == false {
      guard generation == dispatchGeneration, !Task.isCancelled, !secureInput(), checkPermissions(),
            shellBindingRevision?.isCurrent == true, originalLayout?.isCurrent == true,
            canRunShell?() == true, let press = executablePresses?.removeFirst() else { return }
      guard let app = frontmost(), press.target.matches(app),
            let bundle = app.bundleIdentifier, press.review.binding?.matchesScope(bundle) == true else { continue }

      let pinned = press.target.application
      await runShell(press.id, pinned.processIdentifier, press.review, pinned)
    }
  }

  func dispatchShell(
    _ id: String, app: NSRunningApplication, review: InlineShellApproval.Review, event: Input,
    runShell: @escaping RunShell,
  ) {
    let pid = app.processIdentifier
    matchedForDiagnostics = id
    shellPress = PeekKey(event)
    if review.isKeyboardAppleScript, review.compiledAppleScript == nil {
      // Let the workflow scheduler apply the saved execution lane to successive presses.
      let taskID = UUID()
      reviewedAppleScriptTasks[taskID] = Task { [weak self] in
        guard let self else { return }

        defer { reviewedAppleScriptTasks[taskID] = nil }
        guard !Task.isCancelled, !secureInput(), checkPermissions() else { return }

        await runShell(id, pid, review, nil)
      }
    } else if review.requiresPinnedKeyboardTarget {
      enqueue(id, pid: pid, matching: app) { [revision = shellBindingRevision] id, pid in
        guard revision?.isCurrent == true,
              review.shortcutLayout?.isCurrent == true else { return }

        await runShell(id, pid, review, nil)
      }
    } else if review.copyHandoff != nil {
      enqueue(id, pid: pid, matching: app) { [weak self, revision = shellBindingRevision] id, pid in
        guard revision?.isCurrent == true, self?.canPost() == true else { return }

        await runShell(id, pid, review, nil)
      }
    } else if review.usesLegacyDirectShell, review.binding?.keys.count == 1 {
      enqueueDirect(id, app: app, review: review, runShell: runShell)
    } else {
      enqueue(id, pid: pid, matching: app) { [revision = shellBindingRevision, layout = originalLayout] id, pid in
        guard revision?.isCurrent == true, layout?.isCurrent == true else { return }

        await runShell(id, pid, review, nil)
      }
    }
  }

  private func enqueueDirect(
    _ id: String, app: NSRunningApplication, review: InlineShellApproval.Review, runShell: @escaping RunShell,
  ) {
    directPresses = DirectPresses(id: id, app: app)
    enqueue(
      id, pid: app.processIdentifier, matching: app,
    ) { [weak self, revision = shellBindingRevision, layout = originalLayout] id, pid in
      guard let self else { return }

      repeat {
        guard !Task.isCancelled, frontmost() == app, !app.isTerminated,
              !secureInput(), checkPermissions(), revision?.isCurrent == true,
              layout?.isCurrent == true, canRunShell?() == true else { return }

        await runShell(id, pid, review, nil)
        guard !Task.isCancelled, let queued = directPresses?.queued, queued > 0 else { return }

        directPresses?.queued -= 1
      } while true
    }
  }
}
