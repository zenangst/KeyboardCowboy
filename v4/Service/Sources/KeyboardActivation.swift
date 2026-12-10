import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import KeyboardTriggers
import KeyCodeSystem
import MachPortSystem
import OSLog

@MainActor
final class KeyboardActivation {
  static let syntheticSignature: Int64 = 0x4B43_5634
  private static let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
  private nonisolated static let sequenceTimeout = Duration.milliseconds(750)
  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "KeyboardActivation")
  private let startedAt = ContinuousClock.now
  private var tap: MachPortSystem.EventTap?
  private var tapIntercepts = false
  private var applicationObserver: NSObjectProtocol?
  private var peekBoundaries: [NSObjectProtocol] = []
  private(set) var isRemapping = false
  private var remapDisruption: (@MainActor (MachPortSystem.EventTap.Disruption) -> Void)?
  private var binding: (
    matcher: MatchingSession, intercepts: Bool,
    peeks: [String: Command.Application], pressPeek: Peek.Press, releasePeek: Peek.Release,
    run: @MainActor (String, pid_t) async -> Void,
  )?
  private var peek: Peek?
  private var pending: Task<Void, Never>?
  private var original: OriginalBinding?
  private var originalLayout: KeyCodeSystem.Layout.LegacyShortcutLookup?
  private var leader = LeaderInput()
  private var leaderTarget: NSRunningApplication?
  private var leaderTimeout: Task<Void, Never>?
  private let replayPoster = MachPortSystem.KeyboardEventPoster(eventSource: nil, syntheticSignature: syntheticSignature)

  typealias RemapTapFactory = (Int64, @escaping (MachPortSystem.InterceptedEvent) -> MachPortSystem.EventDisposition,
                               @escaping (MachPortSystem.EventTap.Disruption) -> Void) -> MachPortSystem.EventTap
  private let makeRemapTap: RemapTapFactory

  init(makeRemapTap: @escaping RemapTapFactory = {
    .init(syntheticSignature: $0, handler: $1, onDisruption: $2)
  }) {
    self.makeRemapTap = makeRemapTap
  }

  var isRemappingTapEnabled: Bool { isRemapping && tap?.isEnabled == true }

  func replace(
    from document: ConfigurationDocument?, activeModeID: String?,
    pressPeek: @escaping Peek.Press, releasePeek: @escaping Peek.Release,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) {
    clearBinding(replayLeader: true)
    defer { refreshTap() }
    guard let file = document?.file, !file.requiresActivationReview else { return }

    let routes = file.keyboardActivations(activeModeID: activeModeID)
    let canReplay = CGPreflightPostEventAccess()
    let sequences = file.keyboardSequenceActivations().filter { $0.sequence.leaderKey != true || canReplay }
    guard !routes.isEmpty || !sequences.isEmpty, checkPermissions() else { return }

    if let route = routes.first(where: { $0.originalKey != nil }), let key = route.originalKey,
       let bundle = route.chord.bundleIdentifier,
       let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
       layout.keyCode(for: key) == Int(route.chord.keyCode)
    {
      originalLayout = layout
      original = OriginalBinding(id: route.workflowID, code: route.chord.keyCode, bundle: bundle)
    }
    let singleRoutes = routes.filter { $0.originalKey == nil }.map { route in
      let flags = route.chord.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
        switch modifier {
        case .command: flags.insert(.maskCommand)
        case .control: flags.insert(.maskControl)
        case .option: flags.insert(.maskAlternate)
        case .shift: flags.insert(.maskShift)
        case .function: flags.insert(.maskSecondaryFn)
        }
      }
      return (route, flags)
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
      let signatures = route.sequence.chords.map(Self.signature(for:))
      guard let first = signatures.first else { return nil }

      return KeyboardTriggers.Rule(
        workflowID: route.workflowID, signature: first,
        allowedBundleIdentifiers: route.sequence.bundleIdentifier.map { [$0] } ?? [],
        disallowedBundleIdentifiers: route.excludedBundleIdentifiers,
        continuation: Array(signatures.dropFirst()),
        passthrough: route.sequence.leaderKey != true, allowRepeat: false,
      )
    }
    let allRules = rules + sequenceRules
    let peeks = Dictionary(uniqueKeysWithValues: routes.compactMap { route in route.peek.map { (route.workflowID, $0) } })
    binding = (MatchingSession(rules: allRules), original != nil || allRules.contains { !$0.passthrough }, peeks, pressPeek, releasePeek, run)
    if !sequences.isEmpty || !peeks.isEmpty {
      applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
      ) { [weak self] notification in
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated {
          self?.abandonSequence(replay: false)
          self?.peek?.applicationActivated(app)
        }
      }
    }
    if !peeks.isEmpty {
      peekBoundaries = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map { name in
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.resetPeek() }
        }
      }
    }
  }

  private static func signature(
    for chord: ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord,
  ) -> KeyboardTriggers.Signature {
    let flags = chord.modifiers.reduce(into: CGEventFlags()) { flags, modifier in
      switch modifier {
      case .command: flags.insert(.maskCommand)
      case .control: flags.insert(.maskControl)
      case .option: flags.insert(.maskAlternate)
      case .shift: flags.insert(.maskShift)
      case .function: flags.insert(.maskSecondaryFn)
      }
    }
    return .init(keyCode: chord.keyCode, flags: flags.rawValue)
  }

  /// A single tap is installed at a time. Its callback routes physical input
  /// through remapping before trying any workflow binding.
  func startRemapping(
    remap: @escaping @MainActor (MachPortSystem.InterceptedEvent) -> Bool,
    ownedTabDown: @escaping @MainActor () -> Void = {},
    onDisruption: @escaping @MainActor (MachPortSystem.EventTap.Disruption) -> Void,
  ) throws {
    guard !isRemapping else { return }

    stopTap()
    let tap = makeRemapTap(
      Self.syntheticSignature,
      { [weak self] event in
        let forwards = MainActor.assumeIsolated {
          self?.handle(event, remap: remap, ownedTabDown: ownedTabDown, requiresRemapping: true) ?? true
        }
        return forwards ? .passThrough : .suppress
      },
      { [weak self] reason in
        MainActor.assumeIsolated {
          self?.abandonSequence(replay: false)
          self?.leader = .init()
          self?.resetPeek()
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
    refreshTap()
  }

  private func refreshTap() {
    guard !isRemapping else { return }

    let draining = leader.isDraining || peek?.receivedUp == false
    guard binding != nil || draining else {
      stopTap()
      return
    }

    let intercepts = binding?.intercepts == true || draining
    guard tap == nil || tapIntercepts != intercepts else { return }

    stopTap()

    let tap = MachPortSystem.EventTap(
      configuration: .init(
        placement: intercepts ? .headInsertEventTap : .tailAppendEventTap,
        options: intercepts ? .defaultTap : .listenOnly,
        eventMask: intercepts ? MachPortSystem.TapConfiguration.keyboardEventMask : 1 << CGEventType.keyDown.rawValue,
      ),
      syntheticSignature: Self.syntheticSignature,
      handler: { [weak self] event in
        let forwards = MainActor.assumeIsolated {
          self?.handle(event, remap: { _ in true }) ?? true
        }
        return forwards ? .passThrough : .suppress
      },
      onDisruption: { [weak self] _ in
        MainActor.assumeIsolated {
          self?.stopAfterDisruption()
          self?.log.info("Keyboard observation stopped after disruption.")
        }
      },
    )
    do {
      try tap.start()
      self.tap = tap
      tapIntercepts = intercepts
      log.info("Keyboard activation trigger installed.")
    } catch {
      leader = .init()
      resetPeek()
      log.error("Keyboard observation could not start.")
    }
  }

  static func route(
    _ event: MachPortSystem.InterceptedEvent,
    remap: (MachPortSystem.InterceptedEvent) -> Bool,
    match: (MachPortSystem.InterceptedEvent) -> Void,
  ) -> Bool {
    // The EventTap already excludes its signature. Also bypass events posted
    // by other Service input executors, which can use different signatures.
    guard event.event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier)
    else { return true }
    guard remap(event) else { return false }

    if event.type == .keyDown, !event.isRepeat { match(event) }
    return true
  }

  static func signature(for event: MachPortSystem.InterceptedEvent) -> KeyboardTriggers.Signature? {
    .init(eventKeyCode: event.keyCode, flags: event.event.flags.intersection(modifiers).rawValue)
  }

  private func handle(
    _ event: MachPortSystem.InterceptedEvent,
    remap: (MachPortSystem.InterceptedEvent) -> Bool,
    ownedTabDown: () -> Void = {},
    requiresRemapping: Bool = false,
  ) -> Bool {
    var matchesForward = true
    let rawSignature = Self.signature(for: event)
    let forwards = Self.route(event, remap: { event in
      if original?.suppressRepeat(event.type, isRepeat: event.isRepeat) == true { return false }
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
      if let code = UInt16(exactly: event.keyCode),
         leader.suppressPairEvent(event.type, keyCode: code, isRepeat: event.isRepeat)
      {
        // The remapper already observed the down before the leader claimed it.
        if event.type == .keyUp { _ = remap(event) }
        if !leader.isDraining, binding?.intercepts != true, !isRemapping {
          // Reconfigure after returning the last suppressed key-up to this tap.
          Task { [weak self] in self?.refreshTap() }
        }
        return false
      }
      return remap(event)
    }) { event in
      // A fail-open remap may have stopped its tap during the callback.
      if !requiresRemapping || isRemapping { matchesForward = match(event, rawSignature: rawSignature) }
    }
    return forwards && matchesForward
  }

  private func match(_ event: MachPortSystem.InterceptedEvent, rawSignature: KeyboardTriggers.Signature?) -> Bool {
    if let original {
      guard let app = NSWorkspace.shared.frontmostApplication,
            original.matches(code: event.keyCode, flags: event.event.flags, bundleID: app.bundleIdentifier),
            originalLayout?.isCurrent == true, let run = binding?.run else { return true }

      self.original?.matched = true
      enqueue(original.id, pid: app.processIdentifier, run: run)
      return false
    }
    guard pending == nil, let signature = Self.signature(for: event),
          let app = NSWorkspace.shared.frontmostApplication else { return true }

    if let leaderTarget, leaderTarget != app { abandonSequence(replay: false) }
    guard let decision = binding?.matcher.decide(signature, at: startedAt.duration(to: .now),
                                                 pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    else { return true }

    if decision.disposition == .suppress, decision.match == .partial || !leader.prefix.isEmpty,
       !CGPreflightPostEventAccess()
    {
      abandonSequence(replay: false)
      return true
    }

    let previousTarget = leaderTarget
    leaderTimeout?.cancel()
    leaderTimeout = nil
    leaderTarget = nil
    if case let .exact(id) = decision.match, let binding, let command = binding.peeks[id] {
      replay(leader.takePrefix(), to: previousTarget)
      guard peek == nil, signature == rawSignature, let key = PeekKey(event), !IsSecureEventInputEnabled() else {
        return true
      }

      peek = Peek(key: key, at: event.event.timestamp, command: command,
                  source: app, perform: binding.pressPeek)
      return false
    }
    let unused = leader.receive(
      signature, decision: decision,
      extendsPrefix: (binding?.matcher.pendingChordCount ?? 0) > 1,
      completesLeader: binding?.matcher.completesLeader(decision) == true,
    )
    replay(unused, to: previousTarget)
    if !leader.prefix.isEmpty {
      leaderTarget = app
      leaderTimeout = Task { [weak self] in
        do { try await Task.sleep(for: Self.sequenceTimeout) } catch { return }
        guard !Task.isCancelled else { return }

        self?.abandonSequence(replay: true)
      }
    }
    if case let .exact(id) = decision.match, let run = binding?.run {
      enqueue(id, pid: app.processIdentifier, run: run)
    }
    return decision.disposition == .passThrough
  }

  struct MatchingSession {
    private var session: KeyboardTriggers.SequenceSession
    private let leaderIDs: Set<String>
    private var pid: pid_t?

    var pendingChordCount: Int { session.pendingChordCount }

    init(rules: [KeyboardTriggers.Rule]) {
      session = .init(matcher: .init(rules: rules), timeout: KeyboardActivation.sequenceTimeout)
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
        reset()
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
    original = nil
    originalLayout = nil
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
    abandonSequence(replay: true)
    cancelPeek()
    tap?.stop()
    tap = nil
  }

  private func stopAfterDisruption() {
    clearBinding(replayLeader: false)
    leader = .init()
    resetPeek()
    stopTap()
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

  private func abandonSequence(replay shouldReplay: Bool) {
    leaderTimeout?.cancel()
    leaderTimeout = nil
    let unused = leader.takePrefix()
    if shouldReplay { replay(unused, to: leaderTarget) }
    leaderTarget = nil
    binding?.matcher.reset()
  }

  private func replay(_ signatures: [KeyboardTriggers.Signature], to target: NSRunningApplication?) {
    guard !signatures.isEmpty, let target, let launchDate = target.launchDate, !target.isTerminated,
          NSWorkspace.shared.frontmostApplication == target, CGPreflightPostEventAccess() else { return }

    do {
      let pairs = try signatures.map { signature in
        let flags = CGEventFlags(rawValue: signature.flags)
        return try (
          replayPoster.createEvent(keyCode: signature.keyCode, action: .down, flags: flags),
          replayPoster.createEvent(keyCode: signature.keyCode, action: .up, flags: flags),
        )
      }
      for (down, up) in pairs {
        guard NSWorkspace.shared.frontmostApplication == target, target.launchDate == launchDate else { return }

        down.postToPid(target.processIdentifier)
        up.postToPid(target.processIdentifier)
      }
    } catch {
      log.error("Could not prepare unused leader key pairs for replay")
    }
  }

  private func enqueue(_ id: String, pid: pid_t, run: @escaping @MainActor (String, pid_t) async -> Void) {
    pending = Task { [weak self] in
      defer { if !Task.isCancelled { self?.pending = nil } }
      guard let self, !Task.isCancelled, checkPermissions() else { return }

      await run(id, pid)
    }
  }

  private func checkPermissions() -> Bool {
    guard CGPreflightListenEventAccess(), AXIsProcessTrusted() else {
      let remapDisruption = remapDisruption
      stopAfterDisruption()
      remapDisruption?(.userInput)
      log.info("Keyboard activation inactive: Input Monitoring or Accessibility permission is missing.")
      return false
    }

    return true
  }
}
