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
  struct ImportCallbacks {
    let modeActivation: ModeActivation?
    let runInactive: RunInactive?
    let switchLastApp: Peek.LastApplication?
    let allowAppleScript: Bool
  }

  func installImported(
    _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.LegacyShortcutLookup, callbacks: ImportCallbacks,
    canReplay: Bool, needsPosting: inout Bool,
  ) -> [KeyboardTriggers.Rule] {
    let modeActivation = callbacks.modeActivation
    let runInactive = callbacks.runInactive
    var sharedRules: [KeyboardTriggers.Rule] = []
    var approved = file.approvedImportedKeyboardRoutes(layout: layout) { sharedRules.append($0) }
    if let configuration = file.configurations.first, modeActivation != nil {
      let fallbacks = file.inactiveModeFallbacks(layout: layout, approved: approved)
      // Keep conditional fallbacks separate from unconditional approvals.
      cacheOriginalRoutes?(.init(layout: layout, routes: approved, inactive: fallbacks))
      for (id, fallback) in fallbacks where fallback.route.suppressForwardedRepeats == true || runInactive != nil {
        inactiveFallbacks[id] = (.init(configurationID: configuration.id, modeID: fallback.mode), fallback.route)
        approved[id] = fallback.route
      }
      self.runInactive = runInactive
    }
    if !callbacks.allowAppleScript {
      let blocked = approved.filter { $0.value.systemAction == "showNotificationCenter" }.keys
      for id in blocked {
        approved[id] = nil
        inactiveFallbacks[id] = nil
      }
      sharedRules.removeAll { blocked.contains($0.workflowID) }
    }
    switchLastApp = callbacks.switchLastApp
    lastAppIDs = Set(approved.compactMap { $0.value.peeksLastApplication ? $0.key : nil })
    playbackRoutes = approved.filter(\.value.usesPlaybackEdges)
    installModes(file, approved: approved, modeActivation: modeActivation)
    classify(file, approved: approved)
    filterShared(&sharedRules, approved: approved)
    let leaders = installHolds(approved, canReplay: canReplay, needsPosting: &needsPosting)
    installDestinations(file, approved: approved, sharedRules: sharedRules)
    installIncoming(approved)
    let replacements = approved.filter { _, route in
      guard route.replacement != nil, route.keys.count == 1 else { return false }

      if canReplay || route.dispatchesRepeat != true { return true }
      needsPosting = true
      return false
    }
    rebinding.replace(with: replacements, inactiveModes: inactiveFallbacks.mapValues(\.mode))
    importedSession = Self.importedSession(routes: approved)
    return leaders
  }

  private func installModes(_ file: ConfigurationFile, approved: ApprovedRoutes, modeActivation: ModeActivation?) {
    if let configuration = file.configurations.first {
      requiredModes = approved.compactMapValues { route in
        (route.disableModeID ?? route.requiredModeID ?? route.desktopFallback?.inactiveModeID).map { .init(
          configurationID: configuration.id,
          modeID: $0,
        ) }
      }
      inactiveModeIDs = Set(approved.compactMap { $0.value.desktopFallback != nil ? $0.key : nil })
      for (id, route) in approved {
        guard let owner = route.modeLaunch?.ownerID, let mode = requiredModes[id] else { continue }

        modeOverrides[owner] = id
        requiredModes[owner] = mode
      }
      self.modeActivation = modeActivation
    }
  }

  private func classify(_ file: ConfigurationFile, approved: ApprovedRoutes) {
    resizeIDs = Set(approved.compactMap { $0.value.reviewedResize != nil ? $0.key : nil })
    pinnedWindowIDs = Set(
      approved
        .compactMap {
          $0.value.reviewedButton != nil || $0.value.buttonPredicate != nil || $0.value.reviewedTidy != nil || $0
            .value
            .sheetHandoff != nil ? $0.key : nil
        },
    )
    pinnedWindowIDs.formUnion(resizeIDs)
    macroIDs = Set(approved.compactMap { $0.value.navigationMacro != nil ? $0.key : nil })
    pinnedWindowIDs.formUnion(macroIDs)
    staticTextIDs = Set(approved.compactMap { $0.value.reviewedButton?.role == .staticText ? $0.key : nil })
    guardedInputIDs = Set(approved.compactMap { id, route in
      route.wrapperOpen != nil || route.relocatedOpen != nil || route.focusBridge != nil || route
        .spaceBridge != nil || route.textDigest != nil || route.keyboardPairDigest != nil || route
        .menuPassthrough == true || route.sharedMenuLeaf == true ||
        route.isStandalonePlayback || route.guardedSharedPlayback == true || route.sharedDismissal != nil || route
        .sharedOpenNotification != nil || route.sharedOpenNotificationDetails != nil ||
        route.modeSwitch != nil || route.windowSwitcherDigest != nil ||
        ((route.systemAction != nil || route.prefixHoldMilliseconds != nil) && route.claimsSharedPrefix == true) ?
        id :
        nil
    })
    menuIDs = Set(
      file.configurations
        .flatMap(\.groups)
        .flatMap(\.workflows)
        .filter {
          approved[$0.id]?.isStandaloneHide == true || approved[$0.id]?.applicationMenu != nil || approved[$0.id]?
            .menuNoticeDigest != nil || (approved[$0.id] != nil && $0.originalMenuBar != nil)
        }
        .map(\.id),
    )
    repeatableInputIDs = Set(approved.compactMap { id, route in
      route
        .dispatchesRepeat == true &&
        (guardedInputIDs.contains(id) || route.menuHoldDuration != nil || route.reviewedResize != nil ||
          (menuIDs.contains(id) && route.guardedIncomingPaths != nil)) ? id : nil
    })
    guardedInputIDs.formUnion(repeatableInputIDs)
    menuContinuations = approved.compactMapValues(\.requiredSharedContinuations)
  }

  private func filterShared(_ sharedRules: inout [KeyboardTriggers.Rule], approved: ApprovedRoutes) {
    let sharedRoots = Set(
      approved.values
        .filter { $0.claimsSharedPrefix == true }
        .compactMap { $0.keys.first?.signature },
    )
    sharedRules.removeAll { !sharedRoots.contains($0.signature) }
    for (index, rule) in sharedRules.enumerated() {
      guard let review = sharedShellReviews[rule.workflowID], let route = review.binding else { continue }

      if route.isolatedShellContinuations != nil {
        sharedRules.append(contentsOf: route.isolatedShellRules(for: rule))
      } else {
        sharedRules[index] = route.sharedShellRule(rule, requiresOwner: review.requiresPinnedKeyboardTarget)
      }
    }
  }

  private func installHolds(
    _ approved: ApprovedRoutes, canReplay: Bool, needsPosting: inout Bool,
  ) -> [KeyboardTriggers.Rule] {
    var importedLeaders: [KeyboardTriggers.Rule] = []
    let timed = approved
      .filter {
        $0.value.claimsSharedPrefix != true && ($0.value.prefixHoldMilliseconds != nil || $0.value.leaderKey == true)
      }
    for (id, route) in timed where route.leaderKey == true {
      guard canReplay else {
        needsPosting = true
        continue
      }

      let root = route.keys[0].signature.workflowSignature
      heldRoots.insert(root)
      importedLeaders.append(.init(
        workflowID: id,
        signature: root,
        allowedBundleIdentifiers: Set(route.allowedBundles),
        continuation: route.keys.dropFirst().map(\.signature.workflowSignature),
        allowRepeat: false,
        leaderKey: true,
      ))
    }
    importedHoldRoots = Set(timed.values.compactMap { $0.keys.first?.signature })
    guardedHoldRoots = Dictionary(
      grouping: timed.values
        .filter { $0.requiredSharedPrecedingKey != nil || $0.guardedPrecedingKeys != nil },
    ) {
      $0.keys[0].signature.workflowSignature
    }
    importedHoldIDs = Set(timed.keys)
    return importedLeaders
  }

  private func installDestinations(
    _ file: ConfigurationFile,
    approved: ApprovedRoutes,
    sharedRules: [KeyboardTriggers.Rule],
  ) {
    let sharedIDs = Set(sharedRules.filter(\.isAvailable).map(\.workflowID))
    for workflow in file.configurations.flatMap(\.groups).flatMap(\.workflows) {
      if sharedIDs.contains(workflow.id), let route = approved[workflow.id] {
        sharedDestinations[workflow.id] = workflow
        // Keep the approved command available if its bundle disappears before the shortcut completes.
        if route.switchSpaceBundleIdentifier != nil {
          sharedApplicationOpens[workflow.id] = workflow.originalSwitchSpaceApplication
        } else {
          sharedApplicationOpens[workflow.id] = workflow.originalApplicationSequenceOpen
        }
      }
      if let route = approved[workflow.id], isHeldFocus(workflow, route: route) {
        heldFocusIDs.insert(workflow.id)
      }
      guard let route = approved[workflow.id], route.keys.count == 1, route.allowedBundles.isEmpty,
            route.excludedBundleIdentifiers?.isEmpty != false, workflow.commands.count == 1,
            case .navigation(.desktop, _) = workflow.commands[0].content else { continue }

      if modeOverrides[workflow.id] == nil { desktopIDs.insert(workflow.id) }
    }
    if !sharedDestinations.isEmpty {
      sharedSession = .init(
        matcher: .init(rules: sharedRules),
        timeout: Self.sequenceTimeout,
        replayEarlyRollover: true,
      )
    }
  }

  private func isHeldFocus(
    _ workflow: ConfigurationDocument.Workflow, route: ConfigurationFile.ImportedKeyboardRoute,
  ) -> Bool {
    guard route.allowedBundles.isEmpty, route.keys.count == 1,
          route.keys[0].flags & CGEventFlags.maskSecondaryFn.rawValue != 0,
          route.dispatchesRepeat != true,
          workflow.commands.count == 1,
          case let .windowFocus(command) = workflow.commands[0].content else { return false }

    return [Command.WindowFocus.Kind.moveFocusToNextWindowOnLeft,
            .moveFocusToNextWindowOnRight,
            .moveFocusToNextWindowUpwards,
            .moveFocusToNextWindowDownwards].contains(command.kind)
  }

  private func installIncoming(_ approved: ApprovedRoutes) {
    let protectedPaths = approved.compactMap { id, route -> KeyboardTriggers.Rule? in
      guard let path = route.newWindowIncomingPath, let first = path.first else { return nil }

      return .init(
        workflowID: id,
        signature: first.signature,
        allowedBundleIdentifiers: Set(route.allowedBundles),
        continuation: path.dropFirst().map(\.signature),
        passthrough: true,
        allowRepeat: false,
        retainWhileModifierHeld: true,
      )
    }
    if !protectedPaths.isEmpty {
      newWindowIncomingSession = .init(matcher: .init(rules: protectedPaths), timeout: Self.sequenceTimeout)
    }
    let incoming = approved.flatMap { id, route -> [KeyboardTriggers.Rule] in
      if let bridge = route.focusBridge, !bridge.incoming.isEmpty, let key = route.keys.first {
        guardedStandaloneIDs.insert(id)
        return bridge.incoming.map { edge in
          .init(
            workflowID: id,
            signature: edge.prefix.signature,
            allowedBundleIdentifiers: Set([edge.bundle].compactMap(\.self)),
            continuation: [key.signature],
            passthrough: true,
            allowRepeat: false,
          )
        }
      }
      guard let paths = route.guardedIncomingPaths else { return [] }

      guardedStandaloneIDs.insert(id)
      return paths.compactMap { path in
        guard let first = path.first else { return nil }

        return .init(
          workflowID: id,
          signature: first.signature,
          allowedBundleIdentifiers: Set(route.allowedBundles),
          disallowedBundleIdentifiers: Set(route.excludedBundleIdentifiers ?? []),
          continuation: path.dropFirst().map(\.signature),
          passthrough: true,
          allowRepeat: false,
        )
      }
    }
    if !incoming.isEmpty {
      incomingSession = .init(matcher: .init(rules: incoming), timeout: Self.sequenceTimeout)
    }
  }

  static func importedSession(
    file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> KeyboardTriggers.OriginalKeyboardSession? {
    importedSession(routes: file.approvedImportedKeyboardRoutes(layout: layout))
  }

  static func importedSession(
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
  ) -> KeyboardTriggers.OriginalKeyboardSession? {
    let rules = routes.compactMap { id, route -> KeyboardTriggers.Rule? in
      guard route.modeLaunch == nil, route.claimsSharedPrefix != true, route.leaderKey != true,
            route.replacement == nil,
            let first = route.keys.first else { return nil }

      return .init(
        workflowID: id,
        signature: first.signature,
        allowedBundleIdentifiers: Set(route.allowedBundles),
        disallowedBundleIdentifiers: Set(route.excludedBundleIdentifiers ?? []),
        continuation: route.keys.dropFirst().map(\.signature),
        passthrough: route.menuPassthrough == true || route.disableModeID != nil,
        allowRepeat: false,
        holdDuration: route.prefixHoldMilliseconds.map { .milliseconds($0) },
        keepLastPartialMatch: route.prefixHoldMilliseconds != nil && route.generatedKeyboardSequence != nil,
      )
    }
    return rules.isEmpty ? nil : .init(rules: rules)
  }
}
