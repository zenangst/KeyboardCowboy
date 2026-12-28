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
  private static let pointerEvents: [CGEventType] = [
    .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
  ]

  static var pointerEventMask: CGEventMask {
    pointerEvents.reduce(0) { $0 | (1 << $1.rawValue) }
  }

  /// A single tap is installed at a time. Its callback routes physical input
  /// through remapping before trying any workflow binding.
  func startRemapping(
    remap: @escaping @MainActor (MachPortSystem.InterceptedEvent) -> Bool,
    pointerEvent: @escaping @MainActor (MachPortSystem.InterceptedEvent) -> Void = { _ in },
    skippedRemap: @escaping @MainActor (MachPortSystem.InterceptedEvent) -> Void = { _ in },
    shortcutOverride: @escaping @MainActor (UInt16) -> MultiModifierRemapInput.ShortcutOverrideMatch = { _ in .none },
    forwardsContinuation: @escaping @MainActor () -> Bool = { false },
    ownsFreshPair: @escaping @MainActor () -> Bool = { false },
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

          return Self.handleRemapping(event, remap: remap, pointerEvent: pointerEvent, skippedRemap: skippedRemap) {
            self.handle(
              event,
              remap: $0,
              shortcutOverride: shortcutOverride,
              forwardsContinuation: forwardsContinuation,
              ownsFreshPair: ownsFreshPair,
              finishMatch: finishMatch,
              ownedTabDown: ownedTabDown,
              requiresRemapping: true,
            )
          }
        }
        return forwards ? .passThrough : .suppress
      },
      { [weak self] reason in
        MainActor.assumeIsolated {
          guard let self, self.tapGeneration == generation else { return }

          self.invalidateHold = nil
          self.clearBinding(replayLeader: false)
          self.leader = .init()
          self.loseReplacementStream()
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

  private static func handleRemapping(
    _ event: Input, remap: @escaping RemapEvent, pointerEvent: (Input) -> Void, skippedRemap: (Input) -> Void,
    handle: (RemapEvent) -> Bool,
  ) -> Bool {
    if pointerEvents.contains(event.type) {
      pointerEvent(event)
      return true
    }
    var didRemap = false
    let forwards = handle {
      didRemap = true
      return remap($0)
    }
    if !didRemap { skippedRemap(event) }
    return forwards
  }

  func stopRemapping() {
    guard isRemapping else { return }

    stopTap()
    isRemapping = false
    remapDisruption = nil
    invalidateHold = nil
    refreshTap()
  }

  func refreshTap() {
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
        keepPressedLeaderUntilRelease: true,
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
}
