import Carbon
import CoreGraphics
import ModifierRemappingFeature

/// Service adapter for the opt-in collection-based remapper. The legacy Escape
/// and Tab paths keep ownership of their existing sources.
struct MultiModifierRemapInput {
  enum ShortcutOverrideMatch: Equatable {
    case none
    case matched(ModifierRemapping.Document.DualRoleRule.ShortcutOverride)
    case ambiguous
  }

  private(set) var session = ModifierRemapping.MultiSession(rules: [])
  private(set) var delivery = ModifierRemapping.OutputDelivery()
  private(set) var flags: CGEventFlags = []
  private(set) var typingProtectionEnabled = false
  private var typingProtection = TypingProtection()
  private var ownedSources: Set<UInt16> = []
  private var discardedReleases: Set<UInt16> = []
  private var claimedShortcutSources: Set<UInt16> = []
  private var forwardedSources: Set<UInt16> = []
  private var protectedOutputs: Set<UInt16> = []
  private var holdingSources: Set<UInt16> = []
  private var logicalModifiers: Set<UInt16> = []

  var holdDeadlines: [UInt16: Duration] { session.holdDeadlines }
  var isActive: Bool { !session.rules.isEmpty }
  var awaitsSuppressedRelease: Bool { !discardedReleases.isEmpty }
  var hasHold: Bool { !holdDeadlines.isEmpty || !holdingSources.isEmpty }

  mutating func install(
    _ rules: [ModifierRemapping.Rule], typingProtectionEnabled: Bool = false,
  ) -> [ModifierRemapping.Event] {
    let safeRules = rules.filter(Self.canInstall)
    if self.typingProtectionEnabled != typingProtectionEnabled {
      self.typingProtectionEnabled = typingProtectionEnabled
      cancelTypingStreak()
    }
    guard session.rules != safeRules else { return [] }

    let cleanup = reset()
    session = .init(rules: safeRules)
    return cleanup
  }

  mutating func recordTypingKeyDown(at timestamp: UInt64) -> Bool {
    typingProtection.recordDown(at: timestamp)
  }

  mutating func cancelTypingStreak() {
    typingProtection = .init()
  }

  static func canInstall(_ rule: ModifierRemapping.Rule) -> Bool {
    let code = rule.source.keyCode
    let modifiers = ModifierRemapping.Modifier.allCases.map(\.keyCode)
    return code != UInt16(kVK_Escape) && code != UInt16(kVK_Tab) && code != UInt16(kVK_CapsLock)
      && !modifiers.contains(code)
  }

  mutating func receive(
    code: UInt16, type: CGEventType, isRepeat: Bool, flags: CGEventFlags, at time: Duration,
    bypassDualRoleSource: Bool = false, forwardBypassedSource: Bool = false, deferredSource: UInt16? = nil,
  ) -> ModifierRemapping.Decision {
    self.flags = flags
    if consumeDiscardedEdge(code, type: type, isRepeat: isRepeat) { return .init(forwardsInput: false) }
    let phase: ModifierRemapping.Event.Phase
    switch type {
    case .keyDown: phase = isRepeat ? .repeated : .down
    case .keyUp: phase = .up
    default: return .init(forwardsInput: true)
    }
    if let bypassed = bypassedSource(code, phase: phase) { return bypassed }
    let matured = session.holdDeadlines.filter { $0.key != deferredSource && $0.value <= time }.map(\.key)
    let wasOwned = ownedSources.contains(code)
    let decision = session.receive(.init(keyCode: code, phase: phase), at: time, excluding: deferredSource)
    holdingSources.formUnion(matured)
    if bypassDualRoleSource, phase == .down, !wasOwned, !decision.forwardsInput {
      _ = session.receive(.init(keyCode: code, phase: .up), at: time)
      if forwardBypassedSource {
        forwardedSources.insert(code)
      } else {
        claimedShortcutSources.insert(code)
      }
      return .init(output: decision.output, forwardsInput: true)
    }

    if !decision.forwardsInput, phase == .down { ownedSources.insert(code) }
    if phase == .up {
      ownedSources.remove(code)
      holdingSources.remove(code)
    }
    return wasOwned && phase != .down ? .init(output: decision.output, forwardsInput: false) : decision
  }

  mutating func discardPress(_ code: UInt16) -> [ModifierRemapping.Event] {
    holdingSources.remove(code)
    return session.discardPress(code)
  }

  mutating func drain(code: UInt16, type: CGEventType, isRepeat: Bool) -> ModifierRemapping.Decision {
    if consumeDiscardedEdge(code, type: type, isRepeat: isRepeat) { return .init(forwardsInput: false) }
    if type == .keyUp {
      if ownedSources.remove(code) != nil {
        return .init(output: discardPress(code), forwardsInput: false)
      }
      if let decision = bypassedSource(code, phase: .up) { return decision }
    }
    let suppress = type == .keyDown && isRepeat
      && (ownedSources.contains(code) || claimedShortcutSources.contains(code))
    return .init(forwardsInput: !suppress)
  }

  mutating func consumeDiscardedEdge(_ code: UInt16, type: CGEventType, isRepeat: Bool) -> Bool {
    guard discardedReleases.contains(code) else { return false }

    if type == .keyUp || (type == .keyDown && !isRepeat) { discardedReleases.remove(code) }
    if type == .keyDown, !isRepeat { return false }
    return true
  }

  mutating func advance(to time: Duration) -> [ModifierRemapping.Event] {
    let matured = session.holdDeadlines.filter { $0.value <= time }.map(\.key)
    holdingSources.formUnion(matured)
    return session.advance(to: time)
  }

  func shortcutOverride(
    for keyCode: UInt16,
  ) -> ShortcutOverrideMatch {
    let matches = session.rules
      .filter { holdingSources.contains($0.source.keyCode) }
      .flatMap(\.shortcutOverrides)
      .filter { $0.keyCode == keyCode }
    guard matches.count < 2 else { return .ambiguous }

    return matches.first.map(ShortcutOverrideMatch.matched) ?? .none
  }

  func forwardedFlags(_ flags: CGEventFlags) -> CGEventFlags {
    var flags = logicalModifiers.reduce(flags) { flags, keyCode in
      guard let modifier = ModifierRemapping.Modifier.allCases.first(where: { $0.keyCode == keyCode }) else {
        return flags
      }

      return modifier.replacingPressedState(in: flags, with: true) ?? flags
    }
    if session.rules.contains(where: { $0.holdModifier == .function && holdingSources.contains($0.source.keyCode) }) {
      flags.insert(.maskSecondaryFn)
    }

    return flags
  }

  private mutating func bypassedSource(
    _ code: UInt16, phase: ModifierRemapping.Event.Phase,
  ) -> ModifierRemapping.Decision? {
    if forwardedSources.contains(code) {
      if phase == .up { forwardedSources.remove(code) }
      return .init(forwardsInput: true)
    }
    guard claimedShortcutSources.contains(code) else { return nil }

    if phase == .up { claimedShortcutSources.remove(code) }
    return .init(forwardsInput: false)
  }

  mutating func refreshPhysicalFlags(_ flags: CGEventFlags) {
    self.flags = flags
  }

  mutating func reset() -> [ModifierRemapping.Event] {
    cancelTypingStreak()
    discardedReleases.formUnion(ownedSources)
    claimedShortcutSources.removeAll()
    forwardedSources.removeAll()
    ownedSources.removeAll()
    holdingSources.removeAll()
    return session.reset()
  }

  mutating func send(
    _ events: [ModifierRemapping.Event],
    protected: Set<UInt16> = [],
    post: (ModifierRemapping.Event, CGEventFlags) throws -> Void,
  ) throws {
    var outputDelivery = delivery
    var skippedOutputs = protectedOutputs
    defer {
      delivery = outputDelivery
      protectedOutputs = skippedOutputs
    }
    let physicallyPressed = physicallyPressedModifierCodes
    try outputDelivery.send(events) { event in
      if event.phase == .down, protected.contains(event.keyCode) || physicallyPressed.contains(event.keyCode) {
        skippedOutputs.insert(event.keyCode)
        return
      }
      let skipRelease = event.phase == .up && (
        skippedOutputs.remove(event.keyCode) != nil || protected.contains(event.keyCode)
          || physicallyPressed.contains(event.keyCode)
      )
      if skipRelease {
        logicalModifiers.remove(event.keyCode)
        return
      }
      let pressed = event.phase != .up
      let forwarded = forwardedFlags(flags)
      let outputFlags = ModifierRemapping.Modifier.allCases
        .first { $0.keyCode == event.keyCode }
        .flatMap { modifier in
          modifier == .function
            ? (pressed ? forwarded.union(.maskSecondaryFn) : forwarded.subtracting(.maskSecondaryFn))
            : modifier.replacingPressedState(in: forwarded, with: pressed)
        } ?? forwarded
      try post(event, outputFlags)
      updateLogicalModifier(event)
    }
  }

  mutating func recover(
    protected: Set<UInt16> = [],
    post: (ModifierRemapping.Event, CGEventFlags) throws -> Void,
  ) throws {
    var outputDelivery = delivery
    var skippedOutputs = protectedOutputs
    defer {
      delivery = outputDelivery
      protectedOutputs = skippedOutputs
    }
    let physicallyPressed = physicallyPressedModifierCodes
    try outputDelivery.recover { event in
      if skippedOutputs.remove(event.keyCode) != nil {
        logicalModifiers.remove(event.keyCode)
        return
      }
      guard !protected.contains(event.keyCode), !physicallyPressed.contains(event.keyCode) else {
        logicalModifiers.remove(event.keyCode)
        return
      }

      try post(event, flags)
      updateLogicalModifier(event)
    }
  }

  private mutating func updateLogicalModifier(_ event: ModifierRemapping.Event) {
    guard ModifierRemapping.Modifier.allCases.contains(where: { $0.keyCode == event.keyCode }) else { return }

    if event.phase == .up {
      logicalModifiers.remove(event.keyCode)
    } else {
      logicalModifiers.insert(event.keyCode)
    }
  }

  private var physicallyPressedModifierCodes: Set<UInt16> {
    Set(ModifierRemapping.Modifier.allCases.compactMap { modifier in
      if modifier == .function { return flags.contains(.maskSecondaryFn) ? modifier.keyCode : nil }
      return ModifierRemapping.Modifier.transition(keyCode: modifier.keyCode, flags: flags)?.phase == .down
        ? modifier.keyCode
        : nil
    })
  }
}
