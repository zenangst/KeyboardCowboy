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

  static func supportedRule(in document: Remap.Document) -> Remap.Rule? {
    guard let rule = document.mapping?.enabledRule, rule.source == .escape,
          rule.tapKeyCode == source, rule.holdModifier == control else { return nil }

    return rule
  }

  mutating func reset(held: Set<UInt16>, flags: CGEventFlags) {
    if Self.control.replacingPressedState(in: flags, with: false) != nil { self.flags = flags }
    _ = session.reset(physicallyHeldKeys: held)
  }

  mutating func receive(code: UInt16, type: CGEventType, repeat isRepeat: Bool, flags: CGEventFlags,
                        at time: Duration) throws -> Remap.Decision {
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
      transition = .init(keyCode: code, phase: isRepeat ? .repeated : type == .keyUp ? .up : .down)
    }
    let decision = session.receive(transition, at: time)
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
  ) throws -> Bool {
    guard let code = UInt16(exactly: event.keyCode) else { return true }

    if draining, code == Self.source {
      // Some held Escape downs lack the autorepeat flag.
      if event.type == .keyDown { return false }
      if event.type == .keyUp {
        _ = session.receive(.init(keyCode: code, phase: .up), at: time)
        return false
      }
    }
    if draining, delivery.needsRecovery { return true }

    let decision = try receive(code: code, type: event.type, repeat: event.isRepeat,
                               flags: event.event.flags, at: time)
    try delivery.send(decision.output) { try submit($0, post: post) }
    guard decision.forwardsInput else { return false }

    if logicalControl { event.event.flags = forwardedFlags }
    return true
  }

  mutating func submit(_ event: Remap.Event, post: (Remap.Event, CGEventFlags) throws -> Void) throws {
    let isControl = event.keyCode == Self.control.keyCode
    let nextControl = isControl ? event.phase != .up : logicalControl
    if isControl, event.phase == .up,
       Remap.Modifier.transition(keyCode: Self.control.keyCode, flags: flags)?.phase == .down {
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
      projected = flags
    }
    try post(event, projected)
    logicalControl = nextControl
  }
}
