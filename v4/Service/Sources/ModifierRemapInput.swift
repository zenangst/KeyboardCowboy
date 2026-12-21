import CoreGraphics
import MachPortSystem
import ModifierRemappingFeature

/// Policy for the one hardware-validated Service rule. The runtime owns I/O.
struct ModifierRemapInput {
  typealias Remap = ModifierRemapping
  static let source = Remap.Source.escape.keyCode
  static let control = Remap.Modifier.leftControl

  enum Failure: Error { case ambiguousInput }

  var session = Remap.Session()
  private(set) var flags: CGEventFlags = []
  private(set) var logicalControl = false
  private var escapeIsOwned = false
  private var escapePassedThrough = false
  private(set) var reconciledRelease = false
  private var armedAt: UInt64 = 0

  static func supportedRule(in document: Remap.Document) -> Remap.Rule? {
    guard let rule = document.mapping?.enabledRule, rule.source == .escape,
          rule.tapKeyCode == source, rule.holdModifier == control else { return nil }

    return rule
  }

  mutating func reset(held: Set<UInt16>, flags: CGEventFlags) {
    if Self.control.replacingPressedState(in: flags, with: false) != nil { self.flags = flags }
    _ = session.reset(physicallyHeldKeys: held)
  }

  /// New activation follows a physical snapshot, even if the layer already owns the tap.
  mutating func arm(held: Set<UInt16>, flags: CGEventFlags, at timestamp: UInt64, streamGap: Bool = true) {
    reset(held: held, flags: flags)
    let escapeHeld = held.contains(Self.source)
    if streamGap, !escapeHeld, session.awaitsSuppressedRelease {
      _ = session.receive(.init(keyCode: Self.source, phase: .up), at: .zero)
      reconciledRelease = true
    }
    escapeIsOwned = session.awaitsSuppressedRelease
    escapePassedThrough = escapeHeld && !escapeIsOwned
    armedAt = timestamp
  }

  mutating func receive(
    code: UInt16,
    type: CGEventType,
    repeat isRepeat: Bool,
    flags: CGEventFlags,
    at time: Duration,
  ) throws -> Remap.Decision {
    let transition: Remap.Event
    if session.rule != nil, Self.control.replacingPressedState(in: flags, with: true) == nil {
      throw Failure.ambiguousInput
    }
    self.flags = flags
    if type == .flagsChanged {
      if code == Self.source, session.rule != nil { throw Failure.ambiguousInput }
      guard let edge = Remap.Modifier.transition(keyCode: code, flags: flags) else {
        if code == Self.control.keyCode, session.rule != nil { throw Failure.ambiguousInput }
        return .init(forwardsInput: true)
      }

      transition = edge
    } else {
      transition = .init(keyCode: code, phase: type == .keyUp ? .up : isRepeat ? .repeated : .down)
    }
    let decision = session.receive(transition, at: time)
    if code == Self.source {
      if transition.phase == .up { escapeIsOwned = false }
      if transition.phase == .down { escapeIsOwned = !decision.forwardsInput }
    }
    // A real press/release of the owned modifier must not duplicate or end
    // the logical press. Its physical state still participates in cleanup.
    if logicalControl, code == Self.control.keyCode {
      return .init(output: decision.output, forwardsInput: false)
    }
    return decision
  }

  var forwardedFlags: CGEventFlags {
    guard logicalControl else { return flags }

    return Self.control.replacingPressedState(in: flags, with: true) ?? flags
  }

  mutating func route(
    _ event: MachPortSystem.InterceptedEvent, at time: Duration, draining: Bool = false,
    delivery: inout Remap.OutputDelivery,
    post: (Remap.Event, CGEventFlags) throws -> Void,
  ) -> (forwards: Bool, failed: Bool) {
    guard let code = UInt16(exactly: event.keyCode) else { return (true, false) }

    let isEscapeKey = code == Self.source && (event.type == .keyDown || event.type == .keyUp)
    if isEscapeKey, let forwards = pendingEscape(event, at: time, draining: draining) {
      return (forwards, false)
    }
    if draining, delivery.needsRecovery { return (true, false) }
    if event.type == .keyDown, let forwards = earlyDown(event, escape: isEscapeKey) {
      return (forwards, false)
    }
    let decision: Remap.Decision
    do {
      decision = try receive(code: code, type: event.type, repeat: event.isRepeat,
                             flags: event.event.flags, at: time)
    } catch {
      let owned = isEscapeKey && escapeIsOwned
      if owned, event.type == .keyUp {
        _ = session.reset()
        _ = session.receive(.init(keyCode: code, phase: .up), at: time)
        escapeIsOwned = false
      }
      return (!owned, true)
    }
    if isEscapeKey, event.type == .keyUp, session.rule?.tapDuration != nil, decision.output == Self.tap {
      // The shared matcher sees this tap once. Its final disposition owns
      // both replay edges, just as for the configured Tab source.
      event.event.type = .keyDown
      event.event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.event.flags = .maskNonCoalesced
      return (true, false)
    }
    return deliver(decision, event: event.event, delivery: &delivery, post: post)
  }

  private static let tap = [Remap.Event(keyCode: source, phase: .down), Remap.Event(keyCode: source, phase: .up)]

  private mutating func deliver(
    _ decision: Remap.Decision, event: CGEvent, delivery: inout Remap.OutputDelivery,
    post: (Remap.Event, CGEventFlags) throws -> Void,
  ) -> (forwards: Bool, failed: Bool) {
    do {
      try delivery.send(decision.output) { try submit($0, post: post) }
    } catch {
      return (decision.forwardsInput, true)
    }
    guard decision.forwardsInput else { return (false, false) }

    if logicalControl { event.flags = forwardedFlags }
    return (true, false)
  }

  private mutating func pendingEscape(
    _ event: MachPortSystem.InterceptedEvent, at time: Duration, draining: Bool,
  ) -> Bool? {
    if reconciledRelease {
      if event.type == .keyUp {
        reconciledRelease = false
        escapePassedThrough = false
        return false
      }
      if event.isRepeat || event.event.timestamp < armedAt { return false }
      reconciledRelease = false
    }
    if escapePassedThrough {
      if event.type == .keyUp {
        escapePassedThrough = false
        _ = session.receive(.init(keyCode: Self.source, phase: .up), at: time)
      }
      return true
    }
    if session.awaitsSuppressedRelease, draining || session.rule != nil {
      // Some held Escape downs lack the autorepeat flag.
      if event.type == .keyUp {
        escapeIsOwned = false
        _ = session.receive(.init(keyCode: Self.source, phase: .up), at: time)
      }
      return false
    }
    return nil
  }

  private mutating func earlyDown(_ event: MachPortSystem.InterceptedEvent, escape: Bool) -> Bool? {
    if event.event.timestamp < armedAt {
      if escape {
        if escapeIsOwned { return false }
        escapePassedThrough = true
      }
      return true
    }

    guard escape, !escapeIsOwned, let allowed = session.rule?.sourceFlags else { return nil }

    if !allowed.contains(event.event.flags.rawValue) {
      escapePassedThrough = true
      return true
    }
    return nil
  }

  private var physicalControlDown: Bool {
    Remap.Modifier.transition(keyCode: Self.control.keyCode, flags: flags)?.phase == .down
  }

  mutating func submit(_ event: Remap.Event, post: (Remap.Event, CGEventFlags) throws -> Void) throws {
    let isControl = event.keyCode == Self.control.keyCode
    let nextControl = isControl ? event.phase != .up : logicalControl
    if isControl, event.phase == .up, physicalControlDown {
      // Transfer the press to the physical key, which will deliver its own up.
      logicalControl = false
      return
    }
    let projected: CGEventFlags
    if nextControl || isControl {
      guard let updated = Self.control.replacingPressedState(in: flags, with: nextControl) else {
        throw Failure.ambiguousInput
      }

      projected = updated
    } else {
      projected = session.rule?.tapDuration == nil ? flags : .maskNonCoalesced
    }
    try post(event, projected)
    logicalControl = nextControl
  }
}
