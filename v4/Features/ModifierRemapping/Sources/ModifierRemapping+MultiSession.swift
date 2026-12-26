public extension ModifierRemapping {
  /// Independent, opt-in dual-role rules. Unlike `Session`, overlapping
  /// ordinary key presses resolve the earlier pending key as a tap. Modifier
  /// output is logical; the host owns physical-state protection and delivery.
  struct MultiSession: Sendable {
    private struct Press: Sendable {
      let rule: Rule
      let started: Duration
      var holding = false
    }

    public let rules: [Rule]
    private var presses: [UInt16: Press] = [:]
    private var pressOrder: [UInt16] = []
    private var heldModifierCounts: [UInt16: Int] = [:]
    private var heldModifierOrder: [UInt16] = []

    public init(rules: [Rule]) {
      self.rules = rules
    }

    public var holdDeadlines: [UInt16: Duration] {
      presses.compactMapValues { $0.holding ? nil : $0.started + $0.rule.holdDuration }
    }

    public mutating func advance(to time: Duration, excluding deferredSource: UInt16? = nil) -> [Event] {
      var output: [Event] = []
      for source in pressOrder {
        guard source != deferredSource, var press = presses[source], !press.holding,
              time >= press.started + press.rule.holdDuration else {
          continue
        }

        press.holding = true
        presses[source] = press
        let modifier = press.rule.holdModifier.keyCode
        let count = heldModifierCounts[modifier, default: 0]
        heldModifierCounts[modifier] = count + 1
        if count == 0 {
          heldModifierOrder.append(modifier)
          output.append(.init(keyCode: modifier, phase: .down))
        }
      }
      return output
    }

    public mutating func receive(
      _ event: Event, at time: Duration, excluding deferredSource: UInt16? = nil,
    ) -> Decision {
      var output = advance(to: time, excluding: deferredSource)
      if event.phase == .down, !presses.keys.contains(event.keyCode) {
        for source in pressOrder.filter({ $0 != event.keyCode }) {
          guard let press = presses[source], !press.holding else { continue }

          presses.removeValue(forKey: source)
          pressOrder.removeAll { $0 == source }
          output += [.init(keyCode: press.rule.tapKeyCode, phase: .down),
                     .init(keyCode: press.rule.tapKeyCode, phase: .up)]
        }
      }

      if let press = presses[event.keyCode] {
        guard event.phase == .up else { return .init(output: output, forwardsInput: false) }

        output += discardPress(event.keyCode)
        if !press.holding, time >= press.started {
          output += [.init(keyCode: press.rule.tapKeyCode, phase: .down),
                     .init(keyCode: press.rule.tapKeyCode, phase: .up)]
        }
        return .init(output: output, forwardsInput: false)
      }

      if event.phase == .down, let rule = rules.first(where: { $0.source.keyCode == event.keyCode }) {
        presses[event.keyCode] = Press(rule: rule, started: time)
        pressOrder.append(event.keyCode)
        return .init(output: output, forwardsInput: false)
      }
      return .init(output: output, forwardsInput: true)
    }

    public mutating func discardPress(_ source: UInt16) -> [Event] {
      guard let press = presses.removeValue(forKey: source) else { return [] }

      pressOrder.removeAll { $0 == source }
      guard press.holding else { return [] }

      let modifier = press.rule.holdModifier.keyCode
      let count = heldModifierCounts[modifier, default: 0]
      if count > 1 {
        heldModifierCounts[modifier] = count - 1
        return []
      }
      heldModifierCounts.removeValue(forKey: modifier)
      heldModifierOrder.removeAll { $0 == modifier }
      return [.init(keyCode: modifier, phase: .up)]
    }

    public mutating func reset() -> [Event] {
      defer {
        presses.removeAll()
        pressOrder.removeAll()
        heldModifierCounts.removeAll()
        heldModifierOrder.removeAll()
      }
      return heldModifierOrder.reversed().map { .init(keyCode: $0, phase: .up) }
    }
  }
}
