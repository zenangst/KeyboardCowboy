import Carbon
import CoreGraphics
import Foundation
import MachPortSystem
import ModifierRemappingFeature

/// Synchronous host for the Quote / keypad-digit slice. The tap supplies only physical edges.
struct MomentaryLayerInput {
  typealias Remap = ModifierRemapping
  struct Target: Equatable {
    let pid: pid_t
    let launchDate: Date
  }

  typealias Post = (Remap.Event, CGEventFlags, Target) throws -> Void
  static let quote = UInt16(kVK_ANSI_Quote)
  private static let letters = Set([
    kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
    kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
    kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
    kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z,
  ].map(UInt16.init))
  static let keypadDigits = Set([
    kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
    kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
  ].map(UInt16.init))

  private var session = Remap.MomentaryLayerSession()
  private var delivery = Remap.OutputDelivery()
  private var suppressed: Set<UInt16> = []
  private(set) var target: Target?

  var layer: Remap.MomentaryLayer? { session.layer }
  var awaitsSuppressedRelease: Bool { !suppressed.isEmpty && session.awaitsSuppressedRelease }

  static func supports(_ layer: Remap.MomentaryLayer) -> Bool {
    layer.sourceKeyCode == quote && layer.bindings.allSatisfy {
      letters.contains($0.sourceKeyCode) && keypadDigits.contains($0.targetKeyCode)
    }
  }

  func baselineKeys(for layer: Remap.MomentaryLayer?) -> Set<UInt16> {
    var keys = suppressed
    if let layer {
      keys.insert(layer.sourceKeyCode)
      for binding in layer.bindings {
        keys.insert(binding.sourceKeyCode)
        keys.insert(binding.targetKeyCode)
      }
    }
    return keys
  }

  mutating func reset(held: Set<UInt16>) {
    _ = session.reset(physicallyHeldKeys: held)
    suppressed.formIntersection(held)
  }

  /// Drop pending taps, release only accepted output, and keep swallowing owned physical pairs.
  mutating func replace(with layer: Remap.MomentaryLayer?, flags: CGEventFlags, post: Post) -> Bool {
    _ = session.updateLayer(nil)
    do {
      let target = self.target
      try delivery.recover { edge in
        if let target { try post(edge, Self.flags(for: edge, from: flags), target) }
      }
      self.target = nil
      _ = session.updateLayer(layer)
      return true
    } catch {
      return false
    }
  }

  mutating func route(
    _ raw: MachPortSystem.InterceptedEvent, at time: Duration, frontmost: Target?,
    post: Post,
  ) -> (forwards: Bool, failed: Bool) {
    guard let code = UInt16(exactly: raw.keyCode), raw.type == .keyDown || raw.type == .keyUp else {
      return (true, false)
    }

    let flags = raw.event.flags
    var failed = false
    if let target, target != frontmost, layer != nil {
      failed = !replace(with: layer, flags: flags, post: post)
    }

    // A second down from a still-suppressed key can be marked as fresh.
    let phase: Remap.Event.Phase = if raw.type == .keyUp { .up } else if raw.isRepeat || suppressed.contains(code) {
      .repeated
    } else { .down }
    let decision = session.receive(.init(keyCode: code, phase: phase), at: time)
    if phase == .up {
      suppressed.remove(code)
    } else if !decision.forwardsInput {
      suppressed.insert(code)
    }

    if phase == .down, code == layer?.sourceKeyCode, !decision.forwardsInput, target == nil {
      target = frontmost
      if target == nil { _ = replace(with: layer, flags: flags, post: post) }
    }
    if let target, !decision.output.isEmpty {
      do {
        try delivery.send(decision.output) { try post($0, Self.flags(for: $0, from: flags), target) }
      } catch {
        _ = replace(with: nil, flags: flags, post: post)
        failed = true
      }
    }
    if !awaitsSuppressedRelease, !delivery.needsRecovery { target = nil }
    return (decision.forwardsInput, failed)
  }

  private static func flags(for edge: Remap.Event, from eventFlags: CGEventFlags) -> CGEventFlags {
    if keypadDigits.contains(edge.keyCode) { return eventFlags.union(.maskNumericPad) }
    return eventFlags.subtracting(.maskNumericPad)
  }
}
