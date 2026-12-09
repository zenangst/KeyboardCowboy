public extension ModifierRemapping {
  /// One physical key taps itself or holds a layer of physical keycode bindings.
  struct MomentaryLayer: Equatable, Sendable {
    public struct Binding: Equatable, Sendable {
      public let sourceKeyCode: UInt16
      public let targetKeyCode: UInt16

      public init(sourceKeyCode: UInt16, targetKeyCode: UInt16) {
        self.sourceKeyCode = sourceKeyCode
        self.targetKeyCode = targetKeyCode
      }
    }

    public let sourceKeyCode: UInt16
    public let holdDuration: Duration
    public let bindings: [Binding]
    fileprivate let targetsBySource: [UInt16: UInt16]

    /// Only ordinary macOS virtual keycodes are eligible. The activator,
    /// binding sources, and binding targets must all be distinct.
    public init?(sourceKeyCode: UInt16, holdDuration: Duration, bindings: [Binding]) {
      guard holdDuration > .zero, !bindings.isEmpty, Self.isOrdinaryKey(sourceKeyCode) else { return nil }

      var usedCodes: Set<UInt16> = [sourceKeyCode]
      var targetsBySource: [UInt16: UInt16] = [:]
      for binding in bindings {
        guard Self.isOrdinaryKey(binding.sourceKeyCode), Self.isOrdinaryKey(binding.targetKeyCode),
              usedCodes.insert(binding.sourceKeyCode).inserted,
              usedCodes.insert(binding.targetKeyCode).inserted
        else { return nil }

        targetsBySource[binding.sourceKeyCode] = binding.targetKeyCode
      }
      self.sourceKeyCode = sourceKeyCode
      self.holdDuration = holdDuration
      self.bindings = bindings
      self.targetsBySource = targetsBySource
    }

    fileprivate static func isOrdinaryKey(_ keyCode: UInt16) -> Bool {
      // HIToolbox virtual keycodes, excluding modifiers, Fn, media keys and unassigned codes.
      switch keyCode {
      case 0x00 ... 0x33, 0x35, 0x40 ... 0x41, 0x43, 0x45, 0x47, 0x4B ... 0x4C,
           0x4E ... 0x6B, 0x6D ... 0x6F, 0x71 ... 0x7E: true
      default: false
      }
    }
  }

  /// Processes a normalized physical event stream with host-supplied monotonic
  /// time. The hold deadline changes interpretation only; it never emits output.
  struct MomentaryLayerSession: Sendable {
    public private(set) var layer: MomentaryLayer?
    private var presses: [UInt16: Press] = [:]
    private var hasPhysicalBaseline = true

    private enum Press: Equatable, Sendable {
      case released, forwarded, suppressed, discarded
      case activator(tapDeadline: Duration?)
      case mapped(target: UInt16)
    }

    /// Starts at a known all-keys-up boundary.
    public init(layer: MomentaryLayer? = nil) {
      self.layer = layer
    }

    /// After disabling the layer, keep receiving input until this is false.
    public var awaitsSuppressedRelease: Bool {
      presses.values.contains { press in
        switch press {
        case .released, .forwarded: false
        case .suppressed, .discarded, .activator, .mapped: true
        }
      }
    }

    /// Feed physical transitions only. Before the deadline a bound key commits
    /// the hold and an unbound typing key emits the tap before forwarding.
    public mutating func receive(_ event: Event, at time: Duration) -> Decision {
      let key = event.keyCode
      guard MomentaryLayer.isOrdinaryKey(key) else { return .init(forwardsInput: true) }

      switch event.phase {
      case .down:
        return press(key, at: time)
      case .repeated:
        switch presses[key] {
        case let .mapped(target):
          return .init(output: [.init(keyCode: target, phase: .repeated)], forwardsInput: false)
        case .activator, .suppressed, .discarded:
          return .init(forwardsInput: false)
        default:
          presses[key] = .forwarded
          return .init(forwardsInput: true)
        }
      case .up:
        let press = presses.updateValue(.released, forKey: key)
        switch press {
        case let .activator(deadline) where deadline.map { time < $0 } == true:
          return .init(output: Self.tap(key), forwardsInput: false)
        case let .mapped(target):
          return .init(output: [.init(keyCode: target, phase: .up)], forwardsInput: false)
        case .activator, .suppressed, .discarded:
          return .init(forwardsInput: false)
        default:
          return .init(forwardsInput: true)
        }
      }
    }

    /// Cancels taps and releases mapped outputs. Suppressed physical presses
    /// still drain their repeats and ups. Without a snapshot, a target is only
    /// available once its physical release has been observed again.
    /// If delivery failed, use `OutputDelivery.recover` instead of sending the cleanup.
    public mutating func reset(physicallyHeldKeys: Set<UInt16>? = nil) -> [Event] {
      let output = cancelPresses()
      presses = presses.filter { $0.value == .discarded }
      hasPhysicalBaseline = physicallyHeldKeys != nil
      for key in physicallyHeldKeys ?? [] where MomentaryLayer.isOrdinaryKey(key) && presses[key] == nil {
        presses[key] = .forwarded
      }
      return output
    }

    /// Switches or disables the layer, returning cleanup before the next input.
    /// If delivery failed, use `OutputDelivery.recover` instead of sending the cleanup.
    public mutating func updateLayer(_ layer: MomentaryLayer?) -> [Event] {
      guard self.layer != layer else { return [] }

      let output = cancelPresses()
      self.layer = layer
      return output
    }

    private mutating func press(_ key: UInt16, at time: Duration) -> Decision {
      switch presses[key] {
      case .forwarded:
        return .init(forwardsInput: true)
      case .activator, .mapped, .suppressed:
        return .init(forwardsInput: false)
      case .discarded, .released, nil:
        break
      }

      if let layer {
        let source = layer.sourceKeyCode
        if key == source {
          presses[key] = .activator(tapDeadline: time + layer.holdDuration)
          return .init(forwardsInput: false)
        }
        // The synthetic press owns this keycode until its paired physical up.
        if presses.values.contains(.mapped(target: key)) {
          presses[key] = .suppressed
          return .init(forwardsInput: false)
        }
        if case let .activator(deadline) = presses[source] {
          if let target = layer.targetsBySource[key] {
            presses[source] = .activator(tapDeadline: nil)
            if presses[target].map({ $0 == .released }) ?? hasPhysicalBaseline {
              presses[key] = .mapped(target: target)
              return .init(output: [.init(keyCode: target, phase: .down)], forwardsInput: false)
            }
          } else if let deadline, time < deadline {
            presses[source] = .suppressed
            presses[key] = .forwarded
            return .init(output: Self.tap(source), forwardsInput: true)
          }
        }
      }
      presses[key] = .forwarded
      return .init(forwardsInput: true)
    }

    private static func tap(_ key: UInt16) -> [Event] {
      [.init(keyCode: key, phase: .down), .init(keyCode: key, phase: .up)]
    }

    private mutating func cancelPresses() -> [Event] {
      var output: [Event] = []
      for key in presses.keys.sorted() {
        switch presses[key] {
        case .activator, .suppressed:
          presses[key] = .discarded
        case let .mapped(target):
          presses[key] = .discarded
          output.append(.init(keyCode: target, phase: .up))
        default:
          break
        }
      }
      return output
    }
  }
}
