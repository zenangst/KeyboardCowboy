import Carbon

public extension KeyboardTriggers.SequenceSession {
  /// Delivers the pending hold at most once. The host owns the timer.
  mutating func completeHold(
    at time: Duration, frontmostBundleIdentifier: String?, enabledModeIDs: [String] = [],
  ) -> String? {
    guard let pendingHold else { return nil }
    guard time >= pendingHold.startedAt, pendingHold.app == frontmostBundleIdentifier,
          pendingHold.modes == enabledModeIDs
    else {
      cancelHold()
      return nil
    }
    guard time >= pendingHold.deadline else { return nil }

    cancelHold()
    return pendingHold.workflowID
  }

  /// Cancel pending hold behavior on modifier changes without forgetting key-up disposition.
  mutating func cancelHold() {
    pendingHold = nil
    if heldPrefix != nil { clearPrefix() }
  }

  /// Repeats only the last completed binding, with unchanged flags and scope.
  /// A repeat never starts, advances, or extends a pending sequence.
  mutating func receiveRepeat(
    _ signature: KeyboardTriggers.Signature, frontmostBundleIdentifier: String?, enabledModeIDs: [String] = [],
    canRunWorkflow: (String) -> Bool = { _ in true },
  ) -> KeyboardTriggers.Decision {
    let disposition: KeyboardTriggers.Decision.Disposition = suppressedKeyCodes
      .contains(signature.keyCode) ? .suppress : .passThrough
    guard let repeating else { return KeyboardTriggers.Decision(match: .noMatch, disposition: disposition) }

    let changedKey = repeating.signature.keyCode == signature.keyCode && repeating.signature != signature
    guard canRunWorkflow(repeating.workflowID), repeating.app == frontmostBundleIdentifier,
          repeating.modes == enabledModeIDs, !changedKey
    else {
      self.repeating = nil
      return KeyboardTriggers.Decision(match: .noMatch, disposition: disposition)
    }

    let match: KeyboardTriggers.SequenceMatch = repeating
      .signature == signature ? .exact(repeating.workflowID) : .noMatch
    return KeyboardTriggers.Decision(match: match, disposition: disposition)
  }

  /// Pair a release with its key-down even if modifier flags or focus changed.
  /// Releasing an ordinary prefix key does not end the pending sequence.
  mutating func release(keyCode: UInt16) -> KeyboardTriggers.Decision.Disposition {
    finishRelease(keyCode: keyCode, at: nil).disposition
  }

  /// Returns the follow-up for the matching key, strictly after the minimum hold.
  /// Focus may change during the press (for example, when peeking another app).
  mutating func releaseDecision(keyCode: UInt16, at time: Duration) -> KeyboardTriggers.Decision {
    finishRelease(keyCode: keyCode, at: time)
  }

  /// Returns an unused leader tap at most once. The host owns the timer and
  /// must service due replays before routing later key-downs.
  mutating func completeLeaderTap(
    at time: Duration, frontmostBundleIdentifier: String?, enabledModeIDs: [String] = [],
  ) -> KeyboardTriggers.Signature? {
    guard let leader, !leader.used, let releasedAt = leader.releasedAt,
          let deadline = leaderReplayDeadline else { return nil }
    guard time >= releasedAt, app == frontmostBundleIdentifier, modes == enabledModeIDs else {
      clearPrefix()
      return nil
    }
    guard time >= deadline else { return nil }

    clearPrefix()
    return leader.signature
  }

  private mutating func finishRelease(keyCode: UInt16, at time: Duration?) -> KeyboardTriggers.Decision {
    if useLegacyRapidLeaderTap, keyCode != UInt16(kVK_Escape) { lastKeyRelease = time }
    if repeating?.signature.keyCode == keyCode { repeating = nil }
    if pendingHold?.keyCode == keyCode { cancelHold() }
    var taps: [KeyboardTriggers.Signature] = []
    if let heldPrefix, heldPrefix.signature.keyCode == keyCode {
      if let time, let lastInput, time >= lastInput, time < heldPrefix.readyAt, suppressedKeyCodes.contains(keyCode) {
        taps = [heldPrefix.signature]
      }
      clearPrefix()
    }
    var replayDeadline: Duration?
    if leader?.signature.keyCode == keyCode, leader?.releasedAt == nil {
      if let time, let lastInput, time >= lastInput {
        leader?.releasedAt = time
        replayDeadline = leaderReplayDeadline
      } else {
        clearPrefix()
      }
    }
    let disposition: KeyboardTriggers.Decision.Disposition = suppressedKeyCodes
      .remove(keyCode) == nil ? .passThrough : .suppress
    guard let pendingRelease, pendingRelease.keyCode == keyCode else {
      return KeyboardTriggers.Decision(
        match: .noMatch,
        disposition: disposition,
        leaderReplayDeadline: replayDeadline,
        replayTaps: taps,
      )
    }

    self.pendingRelease = nil
    let held = time.map { $0 >= pendingRelease.startedAt && $0 - pendingRelease.startedAt > pendingRelease.minimumHold }
    let match: KeyboardTriggers.SequenceMatch = held == true ? .exact(pendingRelease.workflowID) : .noMatch
    return KeyboardTriggers.Decision(match: match, disposition: disposition, leaderReplayDeadline: replayDeadline)
  }

  private var leaderReplayDeadline: Duration? {
    guard let leader, !leader.used, let releasedAt = leader.releasedAt, let lastInput else { return nil }

    return max(releasedAt, min(releasedAt + Self.leaderGrace, lastInput + timeout))
  }
}
