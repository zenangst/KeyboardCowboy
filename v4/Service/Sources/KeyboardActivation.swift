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

@MainActor
final class KeyboardActivation {
  static let syntheticSignature: Int64 = 0x4B43_5634
  private nonisolated static let sequenceTimeout = Duration.milliseconds(750)
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "KeyboardActivation")
  private let startedAt = ContinuousClock.now
  private var tap: MachPortSystem.EventTap?
  private var tapGeneration: UInt64 = 0
  private var matchedForDiagnostics: String?
  private var bindingRecovery: Task<Void, Never>?
  var restoreKeyboardBindings: (() -> Void)?
  var sessionActive: () -> Bool = { false }
  private var tapIntercepts = false
  private var applicationObserver: NSObjectProtocol?
  private var peekBoundaries: [NSObjectProtocol] = []
  private(set) var isRemapping = false
  private var remapDisruption: (@MainActor (MachPortSystem.EventTap.Disruption) -> Void)?
  private var invalidateHold: (() -> Void)?
  private var binding: (
    matcher: MatchingSession, intercepts: Bool,
    peeks: [String: Command.Application], pressPeek: Peek.Press, releasePeek: Peek.Release,
    run: @MainActor (String, pid_t) async -> Void,
    runMatchedMenu: (@MainActor (String, NSRunningApplication) async -> Void)?,
    runWindow: (@MainActor (String, NSRunningApplication, CGWindowID) async -> Void)?,
  )?
  private var peek: Peek?
  private var lastAppIDs: Set<String> = []
  private var switchLastApp: Peek.LastApplication?
  private var pending: Task<Void, Never>?
  private var repeatWorkflowIDs: Set<String> = []
  private var pendingReplay = false
  private var dispatchGeneration: UInt64 = 0
  private var staticTextIDs: Set<String> = []
  private var textSearch: Task<Void, Never>?
  private var reviewedAppleScriptTasks: [UUID: Task<Void, Never>] = [:]
  private var desktopIDs: Set<String> = []
  private var menuIDs: Set<String> = []
  private var guardedInputIDs: Set<String> = []
  private var requiredModes: [String: LegacyUserModeState.Key] = [:]
  private var inactiveModeIDs: Set<String> = []
  private var inactiveFallbacks: [String: (
    mode: LegacyUserModeState.Key,
    route: ConfigurationFile.ImportedKeyboardRoute
  )] = [:]
  private var runInactive: (@MainActor (String, NSRunningApplication, UUID) async -> Void)?
  private var modeOverrides: [String: String] = [:]
  private var modeActivation: ((LegacyUserModeState.Key, Bool) -> UUID?)?
  private var pinnedWindowIDs: Set<String> = []
  private var resizeIDs: Set<String> = []
  private var macroIDs: Set<String> = []
  private var repeatableInputIDs: Set<String> = []
  private var menuContinuations: [String: [String]] = [:]
  private var heldFocusIDs: Set<String> = []
  private var desktopPending = false
  private var heldFocusPending = false
  private var nextDesktops: [String] = []
  private var original = OriginalInput()
  private var rebinding = OriginalRebinding()
  private var importedSession: KeyboardTriggers.OriginalKeyboardSession?
  private var sharedSession: KeyboardTriggers.SequenceSession?
  private var newWindowIncomingSession: KeyboardTriggers.SequenceSession?
  private var incomingSession: KeyboardTriggers.SequenceSession?
  private var guardedStandaloneIDs: Set<String> = []
  private var sharedDestinations: [String: ConfigurationDocument.Workflow] = [:]
  private var playbackRoutes: [String: ConfigurationFile.ImportedKeyboardRoute] = [:]
  private var importedHoldTarget: (app: NSRunningApplication, keyboardType: Int64)?
  private var importedHoldRoots: Set<KeyboardTriggers.Signature> = []
  private var guardedHoldRoots: [KeyboardTriggers.Signature: [ConfigurationFile.ImportedKeyboardRoute]] = [:]
  private var importedHoldIDs: Set<String> = []
  var originalLayout: KeyCodeSystem.Layout.LegacyShortcutLookup?
  private var shellBindingRevision: ShellBindingRevision?
  private var shellReviews: [KeyboardTriggers.Signature: [(String, InlineShellApproval.Review)]] = [:]
  private var sharedShellReviews: [String: InlineShellApproval.Review] = [:]
  private var sharedShellTarget: (app: NSRunningApplication, keyboardType: Int64, window: CGWindowID?)?
  private struct ShellPrefix {
    let key: KeyboardTriggers.Signature
    let app: NSRunningApplication
    let keyboardType: Int64
    let started: ContinuousClock.Instant
  }

  private var shellPrefix: ShellPrefix?
  private var runShell: (@MainActor (String, pid_t, InlineShellApproval.Review) async -> Void)?
  private var canRunShell: (() -> Bool)?
  private var shellPress: PeekKey?
  private var directPresses: (id: String, app: NSRunningApplication, queued: Int)?
  private var previousShellKey: KeyboardTriggers.Signature?
  private var scopedScriptRoots: Set<KeyboardTriggers.Signature> = []
  private var previousShellTarget: (app: NSRunningApplication, time: ContinuousClock.Instant)?
  private var leader = LeaderInput()
  private var leaderTarget: NSRunningApplication?
  private var pressedLeader: PeekKey?
  private var heldRoots: Set<KeyboardTriggers.Signature> = []
  private var heldQueue: [(id: String, target: NSRunningApplication)] = []
  private var runningHeldWorkflow = false
  private var repeatableLeaders: Set<String> = []
  private var heldRepeats: [PeekKey: (id: String, target: NSRunningApplication, flags: UInt64, window: CGWindowID?)] =
    [:]
  var playbackEdges: [PeekKey: PlaybackEdges.Held] = [:]
  private var leaderTimeout: Task<Void, Never>?
  private var leaderDeadline: ContinuousClock.Instant?
  var sequenceNow: () -> ContinuousClock.Instant = { .now }
  private let replayPoster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil,
    syntheticSignature: syntheticSignature
  )

  typealias RemapTapFactory = (
    Int64,
    @escaping (MachPortSystem.InterceptedEvent) -> MachPortSystem.EventDisposition,
    @escaping (MachPortSystem.EventTap.Disruption) -> Void
  ) -> MachPortSystem.EventTap
  private let makeRemapTap: RemapTapFactory
  var makeBindingTap: (MachPortSystem.TapConfiguration) -> RemapTapFactory = { configuration in
    { .init(configuration: configuration, syntheticSignature: $0, handler: $1, onDisruption: $2) }
  }

  let playbackDelivery: () -> HostInput.KeystrokeDelivery
  var presentNotification: @MainActor (String, SavedCommandNotification.Event) -> Bool = SavedCommandNotification()
    .present
  let postPlaybackEvent: (CGEvent, NSRunningApplication, HostInput.KeystrokeDelivery) -> Void

  let frontmost: () -> NSRunningApplication?
  let canPost: () -> Bool
  private let hasAccess: () -> Bool
  private let frontWindow: (pid_t) -> CGWindowID?
  let secureInput: () -> Bool
  private let postReplay: (CGEvent, pid_t) -> Void

  init(
    makeRemapTap: @escaping RemapTapFactory = {
      .init(
        configuration: .init(
          eventMask: MachPortSystem.TapConfiguration
            .keyboardEventMask | (1 << NSEvent.EventType.systemDefined.rawValue)
        ),
        syntheticSignature: $0,
        handler: $1,
        onDisruption: $2
      )
    },
    frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
    canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
    hasAccess: @escaping () -> Bool = { CGPreflightListenEventAccess() && AXIsProcessTrusted() },
    secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
    frontWindow: @escaping (pid_t) -> CGWindowID? = { pid in
      // Snapshot stacking order without asking the target app for AX data inside the tap.
      let rows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID
      ) as? [[String: Any]]
      return rows?.first {
        $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
      }?[kCGWindowNumber as String] as? CGWindowID
    },
    postReplay: @escaping (CGEvent, pid_t) -> Void = { $0.postToPid($1) },
    playbackDelivery: @escaping () -> HostInput.KeystrokeDelivery = { .systemWide },
    postPlaybackEvent: @escaping (CGEvent, NSRunningApplication, HostInput.KeystrokeDelivery)
      -> Void = { event, target, delivery in
        switch delivery {
        case .systemWide: event.post(tap: .cghidEventTap)
        case .originalApp: event.postToPid(target.processIdentifier)
        }
      }
  ) {
    self.frontmost = frontmost
    self.makeRemapTap = makeRemapTap
    self.canPost = canPost
    self.hasAccess = hasAccess
    self.frontWindow = frontWindow
    self.secureInput = secureInput
    self.postReplay = postReplay
    self.playbackDelivery = playbackDelivery
    self.postPlaybackEvent = postPlaybackEvent
  }

  var isRemappingTapEnabled: Bool { isRemapping && tap?.isEnabled == true }

  static func sharedShellRule(
    _ rule: KeyboardTriggers.Rule,
    binding: ConfigurationFile.ImportedKeyboardRoute,
    requiresOwner: Bool = false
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
      requiresOwnedPrefix: requiresOwner || !rule.allowedBundleIdentifiers.isEmpty
    )
  }

  func replace(
    from document: ConfigurationDocument?, activeModeID: String?,
    shellLocation: ConfigurationLocation? = nil,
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
    if let document, let location = shellLocation, location.isDefault, let runShell,
       let revision = ShellBindingRevision(files: [
         location.url,
         InlineShellApproval.keyboardApprovalURL(at: location)
       ]),
       let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() {
      for (id, review) in InlineShellApproval.approvedKeyboardReviews(in: document, at: location) {
        if let prefixes = review.binding?.scopedScriptPrefixes {
          scopedScriptRoots.formUnion(prefixes.values.map(\.signature))
        }
        if review.binding?.claimsSharedPrefix == true { sharedShellReviews[id] = review }
        else if let key = review.binding?.keys.first { shellReviews[key.signature, default: []].append((id, review)) }
      }
      originalLayout = layout
      shellBindingRevision = revision
      self.canRunShell = canRunShell
      self.runShell = runShell
    }
    let canReplay = canPost()
    var importedLeaders: [KeyboardTriggers.Rule] = []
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

    if routes.contains(where: { $0.originalKey != nil }) || file.hasImportedKeyboardRoutes,
       let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() {
      originalLayout = layout
      var sharedRules: [KeyboardTriggers.Rule] = []
      var approved = file.approvedImportedKeyboardRoutes(layout: layout) { sharedRules.append($0) }
      if let configuration = file.configurations.first, modeActivation != nil {
        let fallbacks = file.inactiveModeFallbacks(layout: layout, approved: approved)
        for (id, fallback) in fallbacks where fallback.route.suppressForwardedRepeats == true || runInactive != nil {
          inactiveFallbacks[id] = (.init(configurationID: configuration.id, modeID: fallback.mode), fallback.route)
          approved[id] = fallback.route
        }
        self.runInactive = runInactive
      }
      self.switchLastApp = switchLastApp
      lastAppIDs = Set(approved.compactMap { $0.value.peeksLastApplication ? $0.key : nil })
      playbackRoutes = approved.filter(\.value.usesPlaybackEdges)
      if let configuration = file.configurations.first {
        requiredModes = approved.compactMapValues { route in
          (route.disableModeID ?? route.requiredModeID ?? route.desktopFallback?.inactiveModeID).map { .init(
            configurationID: configuration.id,
            modeID: $0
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
      resizeIDs = Set(approved.compactMap { $0.value.reviewedResize != nil ? $0.key : nil })
      pinnedWindowIDs = Set(
        approved
          .compactMap {
            $0.value.reviewedButton != nil || $0.value.buttonPredicate != nil || $0.value.reviewedTidy != nil || $0
              .value
              .sheetHandoff != nil ? $0.key : nil }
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
              .menuNoticeDigest != nil || (approved[$0.id] != nil && $0.originalMenuBar != nil) }
          .map(\.id)
      )
      repeatableInputIDs = Set(approved.compactMap { id, route in
        route
          .dispatchesRepeat == true &&
          (guardedInputIDs.contains(id) || route.menuHoldDuration != nil || route.reviewedResize != nil ||
            (menuIDs.contains(id) && route.guardedIncomingPaths != nil)) ? id : nil
      })
      guardedInputIDs.formUnion(repeatableInputIDs)
      menuContinuations = approved.compactMapValues(\.requiredSharedContinuations)
      let sharedRoots = Set(
        approved.values.filter { $0.claimsSharedPrefix == true }
          .compactMap { $0.keys.first?.signature }
      )
      sharedRules.removeAll { !sharedRoots.contains($0.signature) }
      for (index, rule) in sharedRules.enumerated() {
        guard let review = sharedShellReviews[rule.workflowID], let route = review.binding else { continue }

        if route.isolatedShellContinuations != nil {
          sharedRules.append(contentsOf: route.isolatedShellRules(for: rule))
        } else {
          sharedRules[index] = Self.sharedShellRule(
            rule,
            binding: route,
            requiresOwner: review.requiresPinnedKeyboardTarget
          )
        }
      }
      let sharedIDs = Set(sharedRules.filter(\.isAvailable).map(\.workflowID))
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
          leaderKey: true
        ))
      }
      importedHoldRoots = Set(timed.values.compactMap { $0.keys.first?.signature })
      guardedHoldRoots = Dictionary(
        grouping: timed.values
          .filter { $0.requiredSharedPrecedingKey != nil || $0.guardedPrecedingKeys != nil }
      ) {
        $0.keys[0].signature.workflowSignature }
      importedHoldIDs = Set(timed.keys)
      for workflow in file.configurations.flatMap(\.groups).flatMap(\.workflows) {
        if sharedIDs.contains(workflow.id), approved[workflow.id] != nil { sharedDestinations[workflow.id] = workflow }
        if let route = approved[workflow.id], route.allowedBundles.isEmpty, route.keys.count == 1,
           route.keys[0].flags & CGEventFlags.maskSecondaryFn.rawValue != 0,
           route.dispatchesRepeat != true,
           workflow.commands.count == 1,
           case let .windowFocus(command) = workflow.commands[0].content,
           [
             .moveFocusToNextWindowOnLeft,
             .moveFocusToNextWindowOnRight,
             .moveFocusToNextWindowUpwards,
             .moveFocusToNextWindowDownwards
           ].contains(command.kind) {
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
          replayEarlyRollover: true
        )
      }
      let protectedPaths = approved.compactMap { id, route -> KeyboardTriggers.Rule? in
        guard let path = route.newWindowIncomingPath, let first = path.first else { return nil }

        return .init(
          workflowID: id,
          signature: first.signature,
          allowedBundleIdentifiers: Set(route.allowedBundles),
          continuation: path.dropFirst().map(\.signature),
          passthrough: true,
          allowRepeat: false,
          retainWhileModifierHeld: true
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
              allowRepeat: false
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
            allowRepeat: false
          )
        }
      }
      if !incoming.isEmpty {
        incomingSession = .init(matcher: .init(rules: incoming), timeout: Self.sequenceTimeout)
      }
      let replacements = approved.filter { _, route in
        guard route.replacement != nil, route.keys.count == 1 else { return false }

        if canReplay || route.dispatchesRepeat != true { return true }
        needsPosting = true
        return false
      }
      rebinding.replace(with: replacements, inactiveModes: inactiveFallbacks.mapValues(\.mode))
      importedSession = Self.importedSession(routes: approved)
      original.routes = routes.compactMap { route in
        guard let key = route.originalKey, layout.keyCode(for: key) == Int(route.chord.keyCode) else { return nil }

        return OriginalBinding(id: route.workflowID, code: route.chord.keyCode, bundle: route.chord.bundleIdentifier)
      }
    }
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
    let rules = fnAliases + singleRoutes.map { rule(for: $0.0, flags: $0.1) }
    let sequenceRules = sequences.compactMap { route -> KeyboardTriggers.Rule? in
      let signatures = route.sequence.chords.map { KeyboardTriggers.Signature(
        keyCode: $0.keyCode,
        workflowModifiers: $0.modifiers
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
    let allRules = rules + sequenceRules + importedLeaders
    let peeks = Dictionary(uniqueKeysWithValues: routes.compactMap { route in
      route.peek.map { (route.workflowID, $0) } })
    binding = (
      MatchingSession(rules: allRules),
      !shellReviews.isEmpty || rebinding.isInstalled || importedSession != nil || sharedSession != nil || !original
        .routes.isEmpty || allRules.contains { !$0.passthrough },
      peeks,
      pressPeek,
      releasePeek,
      run,
      runMatchedMenu,
      runWindow
    )
    if !sequences.isEmpty || !peeks.isEmpty || importedSession != nil || sharedSession != nil || rebinding
      .isInstalled || !shellReviews.isEmpty {
      applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
      ) { [weak self] notification in
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated {
          self?.shellPrefix = nil
          self?.directPresses = nil
          self?.sharedShellTarget = nil
          if self?.binding?.matcher.retainsAcrossFocus == true || self?.sharedSession?
            .retainsAcrossFocus == true { self?.resetImportedHold() }
          else { self?.abandonSequence(replay: false) }
          self?.heldQueue.removeAll()
          self?.heldRepeats.removeAll()
          self?.releasePlaybackEdges()
          self?.rebinding.cancelRepeat()
          self?.peek?.applicationActivated(app)
        }
      }
    }
    if !peeks.isEmpty || !lastAppIDs.isEmpty {
      peekBoundaries = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map { name in
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.resetPeek() }
        }
      }
    }
  }

  static func importedSession(
    file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) -> KeyboardTriggers.OriginalKeyboardSession? {
    importedSession(routes: file.approvedImportedKeyboardRoutes(layout: layout))
  }

  private static func importedSession(routes: [String: ConfigurationFile.ImportedKeyboardRoute]) -> KeyboardTriggers
    .OriginalKeyboardSession? {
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
        keepLastPartialMatch: route.prefixHoldMilliseconds != nil && route.generatedKeyboardSequence != nil
      )
    }
    return rules.isEmpty ? nil : .init(rules: rules)
  }

  /// A single tap is installed at a time. Its callback routes physical input
  /// through remapping before trying any workflow binding.
  func startRemapping(
    remap: @escaping @MainActor (MachPortSystem.InterceptedEvent) -> Bool,
    forwardsContinuation: @escaping @MainActor () -> Bool = { false },
    finishMatch: @escaping @MainActor (MachPortSystem.InterceptedEvent, Bool) -> Bool = { _, forwards in forwards },
    ownedTabDown: @escaping @MainActor () -> Void = {},
    invalidateHold: @escaping () -> Void = {},
    onDisruption: @escaping @MainActor (MachPortSystem.EventTap.Disruption) -> Void,
  ) throws {
    guard !isRemapping else { return }

    stopTap()
    let generation = tapGeneration
    let tap = makeRemapTap(
      Self.syntheticSignature,
      { [weak self] event in
        let forwards = MainActor.assumeIsolated {
          guard let self, self.tapGeneration == generation else { return true }

          return self.handle(
            event,
            remap: remap,
            forwardsContinuation: forwardsContinuation,
            finishMatch: finishMatch,
            ownedTabDown: ownedTabDown,
            requiresRemapping: true
          )
        }
        return forwards ? .passThrough : .suppress
      },
      { [weak self] reason in
        MainActor.assumeIsolated {
          guard let self, self.tapGeneration == generation else { return }

          self.invalidateHold = nil
          self.clearBinding(replayLeader: false)
          self.leader = .init()
          self.rebinding.lostStream()
          self.resetPeek()
          onDisruption(reason)
        }
      },
    )
    do {
      try tap.start()
      self.tap = tap
      tapIntercepts = true
      isRemapping = true
      remapDisruption = onDisruption
      self.invalidateHold = invalidateHold
    } catch {
      refreshTap()
      throw error
    }
  }

  func stopRemapping() {
    guard isRemapping else { return }

    stopTap()
    isRemapping = false
    remapDisruption = nil
    invalidateHold = nil
    refreshTap()
  }

  private func refreshTap() {
    guard !isRemapping else { return }

    let draining = rebinding.isDraining || leader.isDraining || peek?.receivedUp == false
    guard binding != nil || draining else {
      stopTap()
      return
    }

    let intercepts = binding?.intercepts == true || draining
    guard tap == nil || tapIntercepts != intercepts else { return }

    stopTap()

    let generation = tapGeneration
    let configuration = MachPortSystem.TapConfiguration(
      placement: intercepts ? .headInsertEventTap : .tailAppendEventTap,
      options: intercepts ? .defaultTap : .listenOnly,
      eventMask: intercepts ? MachPortSystem.TapConfiguration.keyboardEventMask : 1 << CGEventType.keyDown.rawValue,
    )
    let tap = makeBindingTap(configuration)(
      Self.syntheticSignature,
      { [weak self] event in
        let forwards = MainActor.assumeIsolated {
          guard let self, self.tapGeneration == generation else { return true }

          return self.handle(event, remap: { _ in true })
        }
        return forwards ? .passThrough : .suppress
      },
      { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.tapGeneration == generation else { return }

          self.stopAfterDisruption()
          self.log.info("Keyboard observation stopped after disruption.")
        }
      },
    )
    do {
      try tap.start()
      self.tap = tap
      tapIntercepts = intercepts
      log.info("Keyboard activation trigger installed.")
      RunDiagnostics.active?.record("keyboard tapInstalled")
    } catch {
      leader = .init()
      resetPeek()
      log.error("Keyboard observation could not start.")
      RunDiagnostics.active?.record("keyboard tapFailed")
      if binding != nil { scheduleBindingRecovery() }
    }
  }

  static func route(
    _ event: MachPortSystem.InterceptedEvent,
    remap: (MachPortSystem.InterceptedEvent) -> Bool,
    afterRemap: (MachPortSystem.InterceptedEvent) -> Bool? = { _ in nil },
    match: (MachPortSystem.InterceptedEvent) -> Void,
  ) -> Bool {
    // The EventTap already excludes its signature. Also bypass events posted
    // by other Service input executors, which can use different signatures.
    guard event.event
      .getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier)
    else { return true }
    guard remap(event) else { return false }

    if let disposition = afterRemap(event) { return disposition }

    if event.event.type == .keyDown, event.event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { match(event) }
    return true
  }

  static func signature(for event: MachPortSystem.InterceptedEvent) -> KeyboardTriggers.Signature? {
    KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue)?.workflowSignature
  }

  private func handle(
    _ event: MachPortSystem.InterceptedEvent,
    remap: (MachPortSystem.InterceptedEvent) -> Bool,
    forwardsContinuation: @escaping () -> Bool = { false },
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
    let matchShared: (MachPortSystem.InterceptedEvent, Bool) -> Bool = { [self] event, commitMiss in
      guard var session = sharedSession, event.event.type == .keyDown, !event.isRepeat else { return false }

      // Tab-as-Fn decorates Return as keypad Enter. Match the physical continuation without changing forwarded events.
      let translatedReturn = session.pendingChordCount > 0 && event.keyCode == kVK_Return &&
        event.logicalKeyCode == kVK_ANSI_KeypadEnter && event.event.flags == physicalFlags.union([
          .maskSecondaryFn,
          .maskNumericPad
        ])
      let flags = translatedReturn ? physicalFlags.union(.maskSecondaryFn) : event.event.flags
      guard !forwardsContinuation(), !requiresRemapping || isRemapping,
            let app = frontmost(), isPhysicalPrefixEvent(event, app: app, translatedReturn: translatedReturn),
            hasAccess(),
            Self.trustedModifiers(physicalFlags, mapped: flags),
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
      let sameTarget = incomingTarget?.app == app && incomingTarget?.app.isTerminated == false && incomingTarget?
        .keyboardType == keyboardType
      if session.heldPrefixSignature != nil, !sameTarget || !canPost() { session.reset() }
      var isIncomingWindowKey = false
      if commitMiss, case .exact = newWindowIncomingSession?.receive(
        signature,
        at: now,
        frontmostBundleIdentifier: app.bundleIdentifier
      ) {
        isIncomingWindowKey = true
      }
      var buttonWindow: CGWindowID?
      let decision = session
        .receiveDecision(signature, at: now, frontmostBundleIdentifier: app.bundleIdentifier) { [self] id in
          guard pinnedWindowIDs.contains(id) else { return canRunSharedDestination(id) }
          guard pending == nil, binding?.runWindow != nil, let route = sharedDestinations[id]?.importedKeyboardRoute,
                app.launchDate != nil || route.reviewedTidy != nil,
                let bundle = app.bundleIdentifier, route.matchesScope(bundle) else { return false }

          if buttonWindow == nil { buttonWindow = frontWindow(app.processIdentifier) ?? 0 }
          return buttonWindow != 0 && frontmost() == app
        }
      if translatedReturn {
        guard case let .exact(id) = decision.match,
              sharedDestinations[id]?.importedKeyboardRoute?.sharedOpenNotification != nil else {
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
      // Owned-only tab leaves are skipped by the matcher's partial availability check.
      if decision.match == .partial, session.pendingChordCount == 1, buttonWindow == nil,
         let bundle = app.bundleIdentifier,
         pinnedWindowIDs.contains(where: { id in
           guard let route = sharedDestinations[id]?.importedKeyboardRoute,
                 route.sheetHandoff?.tabTitle != nil else { return false }

           return route.keys.first?.signature == signature && route.matchesScope(bundle)
         }) {
        buttonWindow = frontWindow(app.processIdentifier)
      }
      if decision.match == .partial || session.heldPrefixSignature != nil,
         session.pendingChordCount == 1 || sameTarget {
        sharedShellTarget = (app, keyboardType, decision.match == .partial ? buttonWindow : incomingTarget?.window)
      }
      if case let .exact(id) = decision.match { matchedForDiagnostics = id }
      if case let .exact(id) = decision.match, let route = playbackRoutes[id], sameTarget,
         beginPlaybackEdges(route: route, event: event, target: app, physicalFlags: physicalFlags) { return true }

      if case let .exact(id) = decision.match, lastAppIDs.contains(id), sameTarget,
         beginLastApplication(id, event: event, app: app) { return true }
      leader.own(keyCode: signature.keyCode, keyboardType: keyboardType, sourcePID: 0)
      if case let .exact(id) = decision.match, let run = binding?.run {
        if lastAppIDs.contains(id) { return true }
        if playbackRoutes[id] != nil { return true }
        if pinnedWindowIDs.contains(id) {
          // Tidy cannot arm its prefix. Its display anchor is the focused window at completion.
          let tidy = sharedDestinations[id]?.importedKeyboardRoute?.reviewedTidy != nil
          guard sameTarget, let window = tidy ? buttonWindow : incomingTarget?.window, window != 0,
                window == buttonWindow,
                let runWindow = binding?.runWindow else { return true }

          enqueue(id, pid: app.processIdentifier) { id, _ in await runWindow(id, app, window) }
        } else if let review = sharedShellReviews[id] {
          guard sameTarget, let runShell, let bundle = app.bundleIdentifier,
                review.binding?.matchesScope(bundle) == true else { return true }

          enqueue(id, pid: app.processIdentifier) { [weak self] id, pid in
            guard !review
              .requiresPinnedKeyboardTarget || (app.launchDate != nil && !app.isTerminated && self?.frontmost() == app)
            else { return }

            await runShell(id, pid, review)
          }
        } else if menuIDs.contains(id) || guardedInputIDs.contains(id), let runMatchedMenu = binding?.runMatchedMenu {
          if guardedInputIDs.contains(id), !sameTarget { return true }
          if repeatableInputIDs.contains(id), let key = PeekKey(event) {
            heldRepeats[key] = (id, app, signature.workflowSignature.flags, nil)
          }
          enqueue(id, pid: app.processIdentifier) { id, _ in await runMatchedMenu(id, app) }
        } else if let route = sharedDestinations[id]?.importedKeyboardRoute, route.generatedKeyboardSequence != nil {
          if route.dispatchesRepeat == true, let key = PeekKey(event) {
            heldRepeats[key] = (id, app, signature.workflowSignature.flags, nil)
          }
          enqueue(id, pid: app.processIdentifier) { [weak self] id, pid in
            guard let self, frontmost() == app, !app.isTerminated else { return }

            await run(id, pid)
          }
        } else if pending != nil { heldQueue.append((id, app)) }
        else { enqueue(id, pid: app.processIdentifier, matching: app, run: run) }
      }
      return true
    }
    var isContinuation = false
    let forwards = Self.route(event, remap: { event in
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
      if let peek {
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
        case .unrelated: break
        }
      }
      // Passthrough menus own repeats, but never the physical release.
      let menuRepeat = event.type == .keyDown && event.isRepeat && PeekKey(event).map { heldRepeats[$0] != nil } == true
      if let code = UInt16(exactly: event.keyCode),
         leader.suppressPairEvent(
           event.type,
           keyCode: code,
           isRepeat: event.isRepeat,
           keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
           sourcePID: event.event.getIntegerValueField(.eventSourceUnixProcessID)
         ) ||
         menuRepeat {
        if let key = PeekKey(event), let repeatBinding = heldRepeats[key] {
          if event.type == .keyUp || frontmost() != repeatBinding.target || secureInput() {
            heldRepeats.removeValue(forKey: key)
          } else if event.isRepeat, let run = binding?.run {
            let guarded = repeatableInputIDs.contains(repeatBinding.id)
            // Owned repeats arrive before the normal remap pass. Recheck the current modifier layer.
            if guarded {
              guard remap(event), Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
                    !forwardsContinuation(), !requiresRemapping || isRemapping else { return false }
            }
            guard Self.signature(for: event)?.flags == repeatBinding.flags else { return false }

            if let route = sharedDestinations[repeatBinding.id]?.importedKeyboardRoute, route.menuHoldDuration != nil,
               route.keys.last?.flags != event.event.flags.rawValue { return false }

            matchedForDiagnostics = repeatBinding.id
            if guarded || sharedDestinations[repeatBinding.id]?.importedKeyboardRoute?.dispatchesRepeat == true {
              // Busy repeats are dropped, not queued past key-up.
              let available = guarded ? pending == nil && canPost() : canRunSharedDestination(repeatBinding.id)
              if available, isPhysicalPrefixEvent(event, app: repeatBinding.target) {
                enqueue(repeatBinding.id, pid: repeatBinding.target.processIdentifier) { [weak self] id, pid in
                  guard let self, heldRepeats[key]?.id == id, frontmost() == repeatBinding.target,
                        !repeatBinding.target.isTerminated else { return }

                  if let window = repeatBinding.window {
                    guard heldRepeats[key]?.window == window else { return }

                    await binding?.runWindow?(id, repeatBinding.target, window)
                  } else if guarded { await binding?.runMatchedMenu?(id, repeatBinding.target) }
                  else { await run(id, pid) }
                }
              }
            } else if pending == nil || runningHeldWorkflow {
              dispatchHeld(repeatBinding.id, to: repeatBinding.target, run: run)
            }
          }
        }
        if event.type == .keyUp, let pressedLeader, pressedLeader == PeekKey(event) {
          abandonSequence(replay: !secureInput())
        }
        // The remapper already observed the down before the leader claimed it.
        if event.type == .keyUp {
          let forwards = remap(event)
          if let prefix = sharedSession?.heldPrefixSignature, prefix.keyCode == code,
             incomingTarget?.keyboardType == event.event.getIntegerValueField(.keyboardEventKeyboardType) {
            let release = sharedSession?.releaseDecision(keyCode: code, at: startedAt.duration(to: .now))
            sharedShellTarget = nil
            if forwards, !forwardsContinuation(), !requiresRemapping || isRemapping,
               let target = incomingTarget?.app, let release, hasAccess(), isPhysicalHoldEvent(event, app: target),
               Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
               event.event.flags.rawValue == prefix.flags {
              replay(release.replayTaps, to: target)
            }
          }
        }
        if !leader.isDraining, binding?.intercepts != true, !isRemapping {
          // Reconfigure after returning the last suppressed key-up to this tap.
          Task { [weak self] in self?.refreshTap() }
        }
        return false
      }
      if event.type == .keyUp, let key = PeekKey(event) { heldRepeats.removeValue(forKey: key) }
      if physicalDown, event.logicalKeyCode == kVK_Tab,
         event.event.flags.contains(.maskControl), !secureInput(),
         matchShared(event, false) {
        ownedTabDown()
        return false
      }
      let forwards = remap(event)
      if physicalDown, !shellReviews.isEmpty || !guardedHoldRoots.isEmpty {
        precedingSignature = KeyboardTriggers.Signature(
          eventKeyCode: event.logicalKeyCode,
          flags: event.event.flags.rawValue
        )
      }
      if !forwards {
        if rebinding.isDraining { rebinding.discardPair(for: event) }
        if importedSession?.hasHeldPrefix == true { resetImportedHold() }
      }
      return forwards
    }, afterRemap: { event in
      if event.event.type == .flagsChanged {
        binding?.matcher.modifiersChanged(flags: event.event.flags.rawValue)
        sharedSession?.modifiersChanged(flags: event.event.flags.rawValue, at: startedAt.duration(to: .now))
        newWindowIncomingSession?.modifiersChanged(flags: event.event.flags.rawValue)
      }
      if importedSession?.hasHeldPrefix == true {
        guard !forwardsContinuation(), !requiresRemapping || isRemapping,
              let app = frontmost(), isPhysicalHoldEvent(event, app: app), physicalFlags == event.event.flags,
              let signature = KeyboardTriggers.Signature(
                eventKeyCode: event.logicalKeyCode,
                flags: event.event.flags.rawValue
              )
        else {
          resetImportedHold()
          return nil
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
          if decision.disposition == .suppress { return false }
        }
      }
      // Observe even a prefix consumed by the shared matcher, without claiming its input.
      if incomingSession != nil, event.event.type == .keyDown, !event.isRepeat,
         let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue) {
        let match = incomingSession?.receive(
          key,
          at: startedAt.duration(to: .now),
          frontmostBundleIdentifier: frontmost()?.bundleIdentifier
        )
        if case .exact = match { isContinuation = true }
        else { isContinuation = (incomingSession?.pendingChordCount ?? 0) > 1 }
      }
      if matchShared(event, true) { return finishMatch(event, false) }
      if rebinding.isInstalled || rebinding.isDraining {
        let disposition = rebinding.receive(
          event,
          bundle: frontmost()?.bundleIdentifier,
          secure: secureInput(),
          modeActivation: modeActivation,
          mayBegin: !isContinuation && !forwardsContinuation() &&
            (!requiresRemapping || isRemapping) && pending == nil && peek == nil &&
            binding?.matcher.pendingChordCount == 0
            && importedSession?.hasPendingPrefix != true && originalLayout?
            .isCurrent == true
        )
        switch disposition {
        case let .dispatchRepeat(down):
          down.post(tap: .cghidEventTap)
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
          return finishMatch(event, true)
        case .unhandled: break
        }
      }
      if event.type != .keyUp, event.event.type == .keyUp { importedSession?.keyUp() }
      if forwardsContinuation() { return true }
      if event.isRepeat, let shellPress, shellPress == PeekKey(event) { return false }
      if event.type == .keyDown, event.isRepeat, importedSession != nil {
        return matchImported(event, app: frontmost()) != .suppress
      }
      return nil
    }) { event in
      // A fail-open remap may have stopped its tap during the callback.
      if !forwardsContinuation(), !requiresRemapping || isRemapping {
        if !event.isRepeat, let runShell, let match = shellMatch(
          event,
          physicalFlags: physicalFlags,
          prefix: incomingShell,
          isContinuation: isContinuation
        ) {
          guard case let .run(id, app, review) = match else {
            matchesForward = finishMatch(event, false)
            return
          }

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

              await runShell(id, pid, review)
            }
          } else if review.requiresPinnedKeyboardTarget {
            enqueue(id, pid: pid) { [weak self] id, pid in
              guard self?.frontmost() == app, !app.isTerminated, self?.shellBindingRevision?.isCurrent == true,
                    review.shortcutLayout?.isCurrent == true else { return }

              await runShell(id, pid, review)
            }
          } else if review.copyHandoff != nil {
            enqueue(id, pid: pid) { [weak self] id, pid in
              guard let self, frontmost() == app, !app.isTerminated, canPost() else { return }

              await runShell(id, pid, review)
            }
          } else if review.usesLegacyDirectShell, review.binding?.keys.count == 1 {
            directPresses = (id, app, 0)
            enqueue(id, pid: pid) { [weak self] id, pid in
              guard let self else { return }

              repeat {
                guard !Task.isCancelled, frontmost() == app, !app.isTerminated,
                      !secureInput(), checkPermissions(), shellBindingRevision?.isCurrent == true,
                      originalLayout?.isCurrent == true, canRunShell?() == true else { return }

                await runShell(id, pid, review)
                guard !Task.isCancelled, let queued = directPresses?.queued, queued > 0 else { return }

                directPresses?.queued -= 1
              } while true
            }
          } else {
            enqueue(id, pid: pid) { id, pid in await runShell(id, pid, review) }
          }
          matchesForward = finishMatch(event, false)
          return
        }
        let forwards = match(
          event,
          rawSignature: rawSignature,
          physicalFlags: physicalFlags,
          isContinuation: isContinuation
        )
        matchesForward = finishMatch(event, forwards)
        if rebinding.observesForwardedPresses, forwards, matchesForward, physicalDown, !isContinuation,
           let app = frontmost() {
          rebinding.observeForwardedPress(
            event,
            bundle: app.bundleIdentifier,
            modeActivation: modeActivation,
            eligible: physicalFlags == event.event.flags && isPhysicalPrefixEvent(
              event,
              app: app
            )
          )
        }
        if event.type == .keyUp {
          importedSession?.keyUp()
          _ = original.suppressRepeat(.keyUp, isRepeat: false)
        }
      }
    }
    if let id = matchedForDiagnostics {
      matchedForDiagnostics = nil
      RunDiagnostics.active?.record(
        forwards && matchesForward ? "matched forwarded" : "matched suppressed",
        workflow: id
      )
    }
    return forwards && matchesForward
  }

  private enum ShellMatch {
    case consume
    case run(String, NSRunningApplication, InlineShellApproval.Review)
  }

  static func trustedModifiers(_ physical: CGEventFlags, mapped: CGEventFlags) -> Bool {
    if mapped == physical || mapped == physical.union(.maskSecondaryFn) { return true }
    guard let control = ModifierRemapInput.control.replacingPressedState(in: physical, with: true) else { return false }

    return mapped == control || mapped == control.union(.maskSecondaryFn)
  }

  private func shellMatch(
    _ event: MachPortSystem.InterceptedEvent,
    physicalFlags: CGEventFlags,
    prefix: ShellPrefix?,
    isContinuation: Bool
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
    guard let (id, review) = matches.first, let route = review.binding else { return nil }

    if review.requiresPinnedKeyboardTarget, route.keys.count == 1 {
      guard matches.count == 1, pending == nil, canRunShell?() == true else { return nil }

      leader.own(keyCode: signature.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
      return .run(id, app, review)
    }
    if review.copyHandoff != nil, !canPost() { return nil }

    if let previousShellKey,
       route.guardedPrecedingKeys?.contains(where: { $0.signature == previousShellKey }) == true { return nil }
    if let prefix = route.scopedScriptPrefixes?[bundle], previousShellKey == prefix.signature,
       let previousShellTarget, previousShellTarget.app == app,
       previousShellTarget.time.duration(to: .now) < Self.sequenceTimeout { return nil }
    if pending != nil, matches.count == 1, directPresses?.id == id, directPresses?.app == app {
      // Distinct taps may arrive before the previous serial process has exited.
      if let queued = directPresses?.queued, queued < 16 { directPresses?.queued += 1 }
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

  private func match(
    _ event: MachPortSystem.InterceptedEvent,
    rawSignature: KeyboardTriggers.Signature?,
    physicalFlags: CGEventFlags,
    isContinuation: Bool
  ) -> Bool {
    guard let signature = Self.signature(for: event),
          let app = frontmost()
    else {
      resetImportedHold()
      return true
    }

    let physical = PeekKey(event)
    let heldCandidate = pressedLeader != nil || heldRoots.contains(signature)
    if let bundle = app.bundleIdentifier,
       let route = guardedHoldRoots[binding?.matcher.pressedLeader ?? signature]?
         .first(where: { $0.leaderKey == true && $0.matchesScope(bundle) }),
       rawSignature != signature || !isPhysicalHoldEvent(event, app: app) || !canBeginGuardedHold(
         route.keys[0].signature,
         bundle: bundle
       ) {
      abandonSequence(replay: false)
      return true
    }
    if heldCandidate {
      guard let physical, event.type == .keyDown, !secureInput(),
            pressedLeader.map({ $0.keyboardType == physical.keyboardType }) ?? true else { return true }

      let targetPID = event.event.getIntegerValueField(.eventTargetUnixProcessID)
      guard targetPID <= 0 || targetPID == app.processIdentifier else { return true }
    }
    let continuingImportedHold = runningHeldWorkflow && importedSession?.hasHeldPrefix == true
    let tabDecorated = rawSignature?.keyCode == UInt16(exactly: event.keyCode) &&
      rawSignature.map { $0.flags & CGEventFlags.maskSecondaryFn.rawValue == 0 } == true &&
      rawSignature.map { $0.flags | CGEventFlags.maskSecondaryFn.rawValue } == signature.flags &&
      event.event.getIntegerValueField(.eventSourceUnixProcessID) == 0 && isPhysicalPrefixEvent(event, app: app)
    if pending != nil, !(runningHeldWorkflow && heldCandidate), !continuingImportedHold {
      // Probe a copy: consume mapped presses without advancing a prefix or queuing another effect.
      if !isContinuation, let physical, binding?.matcher.pendingChordCount == 0,
         var session = importedSession, !session.hasPendingPrefix,
         let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue),
         case let decision = session.keyDown(key, isRepeat: false, bundle: app.bundleIdentifier),
         decision.disposition == .suppress, case let .exact(id) = decision.match,
         !desktopIDs.contains(id), !heldFocusIDs.contains(id), !lastAppIDs.contains(id),
         requiredModes[id] == nil, inactiveFallbacks[id] == nil,
         !pinnedWindowIDs.contains(id) || binding?.runWindow != nil,
         !guardedInputIDs.contains(id) || pinnedWindowIDs.contains(id) || (binding?.runMatchedMenu != nil && canPost()),
         Self.trustedModifiers(physicalFlags, mapped: event.event.flags), isPhysicalPrefixEvent(event, app: app),
         hasAccess() {
        matchedForDiagnostics = id
        RunDiagnostics.active?.record("busy dropped", workflow: id)
        leader.own(keyCode: key.keyCode, keyboardType: physical.keyboardType, sourcePID: 0)
        return false
      }
      // Only global desktop/focus destinations can wait for the in-flight held action.
      if desktopPending || heldFocusPending && tabDecorated,
         nextDesktops.count < 16, originalLayout?.isCurrent == true, !secureInput(),
         event.type == .keyDown, !event.isRepeat,
         let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue),
         var session = importedSession,
         case let .exact(id) = session.keyDown(key, isRepeat: false, bundle: app.bundleIdentifier).match,
         desktopIDs.contains(id) || heldFocusPending && tabDecorated && heldFocusIDs.contains(id) {
        importedSession = session
        matchedForDiagnostics = id
        nextDesktops.append(id)
        if let code = UInt16(exactly: event.keyCode) {
          leader.own(
            keyCode: code,
            keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
            sourcePID: 0
          )
        }
        return false
      }
      if heldFocusPending, tabDecorated, originalLayout?.isCurrent == true, !secureInput(),
         event.type == .keyDown, !event.isRepeat,
         let key = KeyboardTriggers.Signature(eventKeyCode: event.logicalKeyCode, flags: event.event.flags.rawValue),
         var session = importedSession,
         case let .exact(id) = session.keyDown(key, isRepeat: false, bundle: app.bundleIdentifier).match,
         heldFocusIDs.contains(id) {
        matchedForDiagnostics = id
        RunDiagnostics.active?.record("busy dropped", workflow: id)
        importedSession = session
        if let code = UInt16(exactly: event.keyCode) {
          leader.own(
            keyCode: code,
            keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
            sourcePID: 0
          )
        }
        return false
      }
      resetImportedHold()
      return true
    }

    if let leaderTarget, leaderTarget != app { abandonSequence(replay: false) }
    if pending == nil || continuingImportedHold,
       let disposition = matchImported(
         event,
         app: app,
         physical: rawSignature == signature,
         tabDecorated: tabDecorated,
         physicalFlags: physicalFlags,
         isContinuation: isContinuation
       )
    { return disposition == .passThrough }
    if pending == nil, binding?.matcher.pendingChordCount == 0, let run = binding?.run,
       let id = original.claim(
         code: event.logicalKeyCode,
         flags: event.event.flags,
         bundleID: app.bundleIdentifier,
         layoutIsCurrent: originalLayout?.isCurrent == true
       ) {
      enqueue(id, pid: app.processIdentifier, matching: app, run: run)
      return false
    }
    let now = sequenceNow()
    guard let decision = binding?.matcher.decide(
      signature,
      at: startedAt.duration(to: now),
      pid: app.processIdentifier,
      bundleID: app.bundleIdentifier
    )
    else { return true }

    if pending != nil, binding?.matcher.pressedLeader == nil {
      abandonSequence(replay: true)
      return true
    }

    if decision.disposition == .suppress, decision.match != .unavailable,
       decision.match == .partial || !leader.prefix.isEmpty,
       !canPost() {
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
            !secureInput() else {
        return true
      }

      peek = Peek(
        key: key,
        at: event.event.timestamp,
        command: command,
        source: app,
        perform: binding.pressPeek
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
        if let physical, repeatableLeaders.contains(id) { heldRepeats[physical] = (id, app, signature.flags, nil) }
        dispatchHeld(id, to: app, run: run)
      } else if pending == nil { enqueue(id, pid: app.processIdentifier, matching: app, run: run) }
    }
    return decision.disposition == .passThrough
  }

  private func matchImported(
    _ event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication?,
    physical: Bool = false,
    tabDecorated: Bool = false,
    physicalFlags: CGEventFlags? = nil,
    isContinuation: Bool = false
  ) -> KeyboardTriggers.Decision.Disposition? {
    guard importedSession != nil, binding?.matcher.pendingChordCount == 0,
          let app, originalLayout?.isCurrent == true,
          let signature = KeyboardTriggers.Signature(
            eventKeyCode: event.logicalKeyCode,
            flags: event.event.flags.rawValue
          )
    else {
      resetImportedHold()
      return nil
    }

    let wasHeld = importedSession?.hasHeldPrefix == true
    // Owned repeats were consumed upstream. A stray repeat must not seed previousExact.
    if event.isRepeat, importedSession?.hasPendingPrefix != true, let bundle = app.bundleIdentifier,
       inactiveFallbacks.values
         .contains(where: { $0.route.keys.first?.signature == signature && $0.route.matchesScope(bundle) }) {
      return .passThrough
    }
    let mayHold = physical && event.type == .keyDown && importedHoldRoots.contains(signature) && isPhysicalHoldEvent(
      event,
      app: app
    ) &&
      canBeginGuardedHold(signature, bundle: app.bundleIdentifier)
    let decision = importedSession?.keyDown(
      signature,
      isRepeat: event.isRepeat,
      bundle: app.bundleIdentifier,
      at: startedAt.duration(to: .now),
      mayBeginHold: mayHold
    )
    if importedSession?.hasHeldPrefix == true {
      importedHoldTarget = (app, event.event.getIntegerValueField(.keyboardEventKeyboardType))
    } else { importedHoldTarget = nil }
    if let decision { replay(decision.replayTaps, to: app) }
    if case let .exact(id) = decision?.match, let run = binding?.run {
      matchedForDiagnostics = id
      if lastAppIDs.contains(id) {
        guard !isContinuation, let physicalFlags, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
              beginLastApplication(id, event: event, app: app) else { return .passThrough }

        return .suppress
      }
      if let mode = inactiveFallbacks[id]?.mode {
        importedSession?.reset()
        guard !event.isRepeat, !isContinuation, pending == nil, let runInactive,
              let physicalFlags, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
              isPhysicalPrefixEvent(event, app: app), let key = PeekKey(event), let bundle = app.bundleIdentifier,
              let generation = modeActivation?(mode, false) else { return .passThrough }

        if decision?.disposition == .suppress {
          leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
        } else {
          rebinding.observeInactivePress(key, mode: mode, generation: generation, bundle: bundle)
        }
        enqueue(id, pid: app.processIdentifier) { [weak self] id, _ in
          guard let self, modeActivation?(mode, false) == generation, frontmost() == app,
                originalLayout?.isCurrent == true else { return }

          await runInactive(id, app, generation)
        }
        return decision?.disposition
      }
      if let mode = requiredModes[id] {
        // Resolve the owner once. A mode change cancels this press instead of rerouting it.
        importedSession?.reset()
        let override = modeOverrides[id]
        let enabled = override == nil ? !inactiveModeIDs.contains(id) : modeActivation?(mode, true) != nil
        let selected = enabled ? override ?? id : id
        guard !event.isRepeat, !isContinuation, pending == nil, isPhysicalPrefixEvent(event, app: app),
              let activation = modeActivation?(mode, enabled),
              let dispatch = binding?.runMatchedMenu else { return .passThrough }

        if decision?.disposition == .suppress {
          guard canPost(), let physicalFlags, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
                let key = PeekKey(event) else { return .passThrough }

          leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
        } else if !physical { return .passThrough }
        enqueue(selected, pid: app.processIdentifier) { [weak self] id, _ in
          guard self?.modeActivation?(mode, enabled) == activation else { return }

          await dispatch(id, app)
        }
        return decision?.disposition
      }
      if isContinuation, guardedStandaloneIDs.contains(id) {
        importedSession?.reset()
        return .passThrough
      }
      if let route = playbackRoutes[id] {
        guard let physicalFlags, beginPlaybackEdges(
          route: route,
          event: event,
          target: app,
          physicalFlags: physicalFlags
        ) else { return .passThrough }

        return .suppress
      }
      if pinnedWindowIDs.contains(id) {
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
            heldRepeats[key] = (id, app, signature.workflowSignature.flags, window)
          }
        }
        enqueue(id, pid: app.processIdentifier) { id, _ in await run(id, app, window) }
      } else if guardedInputIDs.contains(id) {
        guard let run = binding?.runMatchedMenu, let physicalFlags,
              Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
              isPhysicalHoldEvent(event, app: app) else { return .passThrough }

        if repeatableInputIDs.contains(id), let key = PeekKey(event) {
          if decision?.disposition == .suppress {
            leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
          }
          heldRepeats[key] = (id, app, signature.workflowSignature.flags, nil)
        }
        enqueue(id, pid: app.processIdentifier) { id, _ in await run(id, app) }
      } else if menuIDs.contains(id), let runMatchedMenu = binding?.runMatchedMenu {
        if guardedStandaloneIDs.contains(id), decision?.disposition == .suppress, let key = PeekKey(event) {
          leader.own(keyCode: signature.keyCode, keyboardType: key.keyboardType, sourcePID: 0)
        }
        // A shared prefix with no runnable destination can pass through instead of owning the leaf.
        if let owners = menuContinuations[id],
           !isPhysicalPrefixEvent(event, app: app) || !owners.allSatisfy(canRunSharedDestination) { return .suppress }

        enqueue(id, pid: app.processIdentifier) { id, _ in await runMatchedMenu(id, app) }
      } else if wasHeld, importedHoldIDs.contains(id) { dispatchHeld(id, to: app, run: run) }
      else if pending == nil {
        heldFocusPending = tabDecorated && heldFocusIDs.contains(id)
        enqueue(id, pid: app.processIdentifier, matching: app, run: run)
      }
    }
    // A passthrough match is final. Falling through resets its repeat state.
    if case .exact = decision?.match { return decision?.disposition }
    return decision?.disposition == .suppress ? .suppress : nil
  }

  private func beginLastApplication(
    _ id: String,
    event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication
  ) -> Bool {
    guard let switchLastApp, !event.isRepeat, event.type == .keyDown, peek == nil, pending == nil,
          hasAccess(), app.launchDate != nil, isPhysicalPrefixEvent(event, app: app),
          let key = PeekKey(event) else { return false }

    peek = Peek(key: key, at: event.event.timestamp, source: app, workflowID: id, switchApp: switchLastApp)
    return true
  }

  private func canRunSharedDestination(_ id: String) -> Bool {
    if lastAppIDs.contains(id) { return pending == nil && switchLastApp != nil }
    if sharedShellReviews[id] != nil {
      return pending == nil && canRunShell?() == true && shellBindingRevision?.isCurrent == true
    }
    guard let workflow = sharedDestinations[id] else { return false }

    if playbackRoutes[id] != nil { return pending == nil && canPost() }
    if guardedInputIDs.contains(id) { return pending == nil && canPost() && binding?.runMatchedMenu != nil }
    if menuIDs.contains(id) { return pending == nil && binding?.runMatchedMenu != nil }
    if workflow.importedKeyboardRoute?.generatedKeyboardSequence != nil { return canPost() && pending == nil }
    if workflow.importedKeyboardRoute?.application != nil { return true }
    if workflow.importedKeyboardRoute?.switchSpaceBundleIdentifier != nil,
       let command = workflow.originalSwitchSpaceApplication { return ServiceRunner.hasSavedApplication(command) }
    if let command = workflow.originalApplicationSequenceOpen { return ServiceRunner.hasSavedApplication(
      command,
      requiresRegisteredURL: false
    ) }
    if workflow.importedKeyboardRoute?.keys.count == 3 { return workflow.originalFolderOpenDestination != nil }
    return workflow.originalOpenDestination != nil
  }

  private func canBeginGuardedHold(_ key: KeyboardTriggers.Signature, bundle: String?) -> Bool {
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
      canRunWorkflow: canRunSharedDestination
    ) == true
  }

  private func isPhysicalHoldEvent(_ event: MachPortSystem.InterceptedEvent, app: NSRunningApplication) -> Bool {
    canPost() && isPhysicalPrefixEvent(event, app: app)
  }

  func isPhysicalPrefixEvent(
    _ event: MachPortSystem.InterceptedEvent,
    app: NSRunningApplication,
    translatedReturn: Bool = false
  ) -> Bool {
    guard let key = PeekKey(event), key.code == event.logicalKeyCode || translatedReturn,
          event.event.type == event.type,
          !secureInput(),
          originalLayout?.isCurrent == true, !app.isTerminated else { return false }

    let pid = event.event.getIntegerValueField(.eventTargetUnixProcessID)
    guard pid <= 0 || pid == app.processIdentifier else { return false }

    return importedHoldTarget.map { $0.app == app && $0.keyboardType == key.keyboardType } ?? true
  }

  private func resetImportedHold() {
    importedSession?.reset()
    importedHoldTarget = nil
  }

  struct MatchingSession {
    private var session: KeyboardTriggers.SequenceSession
    private let leaderIDs: Set<String>
    private var pid: pid_t?

    var pendingChordCount: Int { session.pendingChordCount }
    var retainsAcrossFocus: Bool { session.retainsAcrossFocus }
    mutating func modifiersChanged(flags: UInt64) { session.modifiersChanged(flags: flags) }
    var pressedLeader: KeyboardTriggers.Signature? { session.pressedLeader }

    init(rules: [KeyboardTriggers.Rule]) {
      session = .init(
        matcher: .init(rules: rules),
        timeout: KeyboardActivation.sequenceTimeout,
        keepPressedLeaderUntilRelease: true
      )
      leaderIDs = Set(rules.lazy.filter { !$0.passthrough && !$0.continuation.isEmpty }.map(\.workflowID))
    }

    func completesLeader(_ decision: KeyboardTriggers.Decision) -> Bool {
      guard case let .exact(id) = decision.match else { return false }

      return leaderIDs.contains(id)
    }

    mutating func receive(
      _ signature: KeyboardTriggers.Signature, at time: Duration, pid: pid_t, bundleID: String?,
    ) -> String? {
      guard case let .exact(id) = decide(signature, at: time, pid: pid, bundleID: bundleID).match else { return nil }

      return id
    }

    mutating func decide(
      _ signature: KeyboardTriggers.Signature, at time: Duration, pid: pid_t, bundleID: String?,
    ) -> KeyboardTriggers.Decision {
      if self.pid != pid {
        if !retainsAcrossFocus { reset() }
        self.pid = pid
      }
      return session.receiveDecision(signature, at: time, frontmostBundleIdentifier: bundleID)
    }

    mutating func reset() {
      pid = nil
      session.reset()
    }
  }

  /// Stop workflow matching independently of the remaps file and active tap.
  func stop() {
    clearBinding(replayLeader: true)
    refreshTap()
  }

  private func clearBinding(replayLeader: Bool) {
    bindingRecovery?.cancel()
    bindingRecovery = nil
    repeatWorkflowIDs.removeAll()
    pendingReplay = false
    releasePlaybackEdges()
    invalidateHold?()
    cancelDesktopDispatch()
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
    playbackRoutes.removeAll()
    importedHoldRoots.removeAll()
    importedHoldIDs.removeAll()
    originalLayout = nil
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
    previousShellKey = nil
    previousShellTarget = nil
    scopedScriptRoots.removeAll()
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

  private func stopTap() {
    bindingRecovery?.cancel()
    bindingRecovery = nil
    tapGeneration &+= 1
    releasePlaybackEdges()
    rebinding.lostStream()
    abandonSequence(replay: true)
    cancelPeek()
    tap?.stop()
    tap = nil
  }

  private func stopAfterDisruption() {
    RunDiagnostics.active?.record("keyboard disrupted")
    let shouldRestore = !isRemapping && binding != nil
    clearBinding(replayLeader: false)
    leader = .init()
    resetPeek()
    stopTap()
    if shouldRestore { scheduleBindingRecovery() }
  }

  private func scheduleBindingRecovery(needsPosting: Bool = false) {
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

  private func resetPeek() {
    peek?.cancel()
    peek = nil
  }

  /// Cancel effects without forwarding a key-up whose key-down was consumed.
  func cancelPeek() {
    peek?.cancel()
    if peek?.receivedUp == true { peek = nil }
  }

  private func drainExpiredLeader() {
    guard let leaderDeadline, sequenceNow() >= leaderDeadline else { return }

    abandonSequence(replay: hasAccess())
  }

  private func abandonSequence(replay shouldReplay: Bool) {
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

  private func replay(_ signatures: [KeyboardTriggers.Signature], to target: NSRunningApplication?) {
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

  private func dispatchHeld(
    _ id: String,
    to target: NSRunningApplication,
    run: @escaping @MainActor (String, pid_t) async -> Void
  ) {
    if pending != nil { heldQueue.append((id, target)) }
    else {
      runningHeldWorkflow = true
      enqueue(id, pid: target.processIdentifier, matching: target, run: run)
    }
  }

  func cancelTextSearch() {
    textSearch?.cancel()
    textSearch = nil
  }

  // An interruption may end before the main actor runs the task, even while the tap drains.
  func invalidateQueuedDispatch() {
    dispatchGeneration &+= 1
    // A replay may already be awaiting fresh focus when the input session ends.
    if pendingReplay {
      pending?.cancel()
      pending = nil
      pendingReplay = false
    }
  }

  private func enqueue(
    _ id: String,
    pid: pid_t,
    matching app: NSRunningApplication? = nil,
    run: @escaping @MainActor (String, pid_t) async -> Void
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
      while generation == dispatchGeneration, !Task.isCancelled, !heldQueue.isEmpty {
        let next = heldQueue.removeFirst()
        guard frontmost() == next.target, !secureInput(), checkPermissions() else { continue }

        await run(next.id, next.target.processIdentifier)
      }
      while generation == dispatchGeneration, !Task.isCancelled, !nextDesktops.isEmpty, !secureInput(),
            checkPermissions(),
            let app = frontmost() {
        await run(nextDesktops.removeFirst(), app.processIdentifier)
      }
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

  private func checkPermissions() -> Bool {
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
