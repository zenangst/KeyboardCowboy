import AppKit
import MachPortSystem

extension KeyboardActivation {
  struct ReplacementDown {
    let target: ModifierRemapRuntime.Target
    let code: UInt16
    let flags: CGEventFlags
  }

  func replacementTarget(for input: Input, app: NSRunningApplication?) -> ModifierRemapRuntime.Target? {
    ModifierRemapRuntime.tabEventTarget(
      frontmost: .init(app), eventPID: input.event.getIntegerValueField(.eventTargetUnixProcessID),
    )
  }

  func finishReplacementForward(
    _ input: Input, target: ModifierRemapRuntime.Target?, remapperOwnsPair: Bool, finishMatch: Finish,
  ) -> Bool {
    let generation = tapGeneration
    let forwarded = finishMatch(input, true)
    guard tapGeneration == generation, input.type == .keyDown else { return forwarded }

    if !forwarded {
      rebinding.discardPair(for: input)
    } else if !remapperOwnsPair, let target {
      recordReplacementDown(input, target: target)
    }
    return forwarded
  }

  private func recordReplacementDown(_ input: Input, target: ModifierRemapRuntime.Target) {
    // A same-key rewrite can still be released by the physical key after a stopped tap.
    guard let key = PeekKey(input), !input.isRepeat, input.event.type == .keyDown,
          let code = UInt16(exactly: input.logicalKeyCode), Int64(code) != key.code else { return }

    replacementDowns[key] = .init(target: target, code: code, flags: input.event.flags)
  }

  func drainsReleasedReplacement(_ input: Input) -> Bool {
    guard !replacementDowns.isEmpty || !releasedReplacementSources.isEmpty else { return false }
    guard !secureInput() else {
      replacementDowns.removeAll()
      releasedReplacementSources.removeAll()
      return false
    }
    guard let key = PeekKey(input), input.type == .keyDown || input.type == .keyUp else { return false }

    if let down = replacementDowns[key], replacementTarget(for: input, app: frontmost()) != down.target {
      releaseReplacement(key)
    }
    guard releasedReplacementSources.contains(key) else { return false }

    rebinding.discardPair(for: input)
    if input.type == .keyUp || !input.isRepeat { releasedReplacementSources.remove(key) }
    return input.type == .keyUp || input.isRepeat
  }

  func finishReplacementUp(_ input: Input, forwarded: Bool) {
    guard input.type == .keyUp, let key = PeekKey(input), let down = replacementDowns.removeValue(forKey: key)
    else { return }

    if !forwarded || input.event.type != .keyUp || input.logicalKeyCode != Int64(down.code) {
      postReplacementUp(down)
    }
  }

  func releaseDisplacedReplacements() {
    guard !replacementDowns.isEmpty else { return }

    let target = ModifierRemapRuntime.target(for: frontmost())
    for (key, down) in replacementDowns where down.target != target { releaseReplacement(key) }
  }

  private func releaseReplacement(_ key: PeekKey) {
    guard let down = replacementDowns.removeValue(forKey: key) else { return }

    releasedReplacementSources.insert(key)
    postReplacementUp(down)
  }

  func loseReplacementStream() {
    let downs = replacementDowns
    replacementDowns.removeAll()
    releasedReplacementSources.removeAll()
    rebinding.lostStream()
    for down in downs.values { postReplacementUp(down) }
  }

  private func postReplacementUp(_ down: ReplacementDown) {
    guard !secureInput(), canPost(),
          (try? ModifierRemapRuntime.matchesTarget(
            down.target, application: runningReplacementApplication(down.target.pid),
          )) == true,
          let up = try? replayPoster.createEvent(keyCode: down.code, action: .up, flags: down.flags),
          !secureInput(), canPost() else { return }

    postReplay(up, down.target.pid)
  }
}
