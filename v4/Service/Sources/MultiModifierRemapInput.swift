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
  private var ownedSources: Set<UInt16> = []
  private var discardedReleases: Set<UInt16> = []
  private var protectedOutputs: Set<UInt16> = []
  private var holdingSources: Set<UInt16> = []
  private var logicalModifiers: Set<UInt16> = []

  var holdDeadlines: [UInt16: Duration] { session.holdDeadlines }
  var isActive: Bool { !session.rules.isEmpty }
  var awaitsSuppressedRelease: Bool { !discardedReleases.isEmpty }

  mutating func install(_ rules: [ModifierRemapping.Rule]) -> [ModifierRemapping.Event] {
    let safeRules = rules.filter(Self.canInstall)
    guard session.rules != safeRules else { return [] }

    let cleanup = reset()
    session = .init(rules: safeRules)
    return cleanup
  }

  static func canInstall(_ rule: ModifierRemapping.Rule) -> Bool {
    let code = rule.source.keyCode
    let modifiers = ModifierRemapping.Modifier.allCases.map(\.keyCode)
    return code != UInt16(kVK_Escape) && code != UInt16(kVK_Tab) && code != UInt16(kVK_CapsLock)
      && !modifiers.contains(code)
  }

  mutating func receive(
    code: UInt16, type: CGEventType, isRepeat: Bool, flags: CGEventFlags, at time: Duration,
  ) -> ModifierRemapping.Decision {
    self.flags = flags
    if discardedReleases.contains(code) {
      if type == .keyUp { discardedReleases.remove(code) }
      return .init(forwardsInput: false)
    }
    let phase: ModifierRemapping.Event.Phase
    switch type {
    case .keyDown: phase = isRepeat ? .repeated : .down
    case .keyUp: phase = .up
    default: return .init(forwardsInput: true)
    }
    let matured = session.holdDeadlines.filter { $0.value <= time }.map(\.key)
    let wasOwned = ownedSources.contains(code)
    let decision = session.receive(.init(keyCode: code, phase: phase), at: time)
    holdingSources.formUnion(matured)
    if !decision.forwardsInput, phase == .down { ownedSources.insert(code) }
    if phase == .up {
      ownedSources.remove(code)
      holdingSources.remove(code)
    }
    return wasOwned && phase == .up ? .init(output: decision.output, forwardsInput: false) : decision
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
    logicalModifiers.reduce(flags) { flags, keyCode in
      guard let modifier = ModifierRemapping.Modifier.allCases.first(where: { $0.keyCode == keyCode }) else {
        return flags
      }

      return modifier.replacingPressedState(in: flags, with: true) ?? flags
    }
  }

  mutating func refreshPhysicalFlags(_ flags: CGEventFlags) {
    self.flags = flags
  }

  mutating func reset() -> [ModifierRemapping.Event] {
    discardedReleases.formUnion(ownedSources)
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
      if event.phase == .up {
        if skippedOutputs.remove(event.keyCode) != nil || protected.contains(event.keyCode)
          || physicallyPressed.contains(event.keyCode) {
          logicalModifiers.remove(event.keyCode)
          return
        }
      }
      let pressed = event.phase != .up
      let outputFlags = ModifierRemapping.Modifier.allCases
        .first { $0.keyCode == event.keyCode }
        .flatMap { modifier in
          modifier == .function
            ? (pressed ? flags.union(.maskSecondaryFn) : flags.subtracting(.maskSecondaryFn))
            : modifier.replacingPressedState(in: flags, with: pressed)
        } ?? flags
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
