import Commands
import Configuration
import CoreGraphics
import Foundation
import KeyboardTriggers
import MachPortSystem

extension KeyboardActivation {
  /// Down/up ownership uses the physical code captured
  /// before modifier remapping; lookup uses the code and flags on the shared event afterward.
  struct OriginalRebinding {
    typealias Route = ConfigurationFile.ImportedKeyboardRoute
    enum Disposition { case unhandled, forward(Command.Metadata?), suppress, dispatchRepeat(CGEvent) }

    private var routes: [KeyboardTriggers.Signature: [Route]] = [:]
    private var forwarded: [KeyboardTriggers.Signature: Route] = [:]
    private var inactive: [KeyboardTriggers.Signature: LegacyUserModeState.Key] = [:]
    private struct Observation {
      let mode: LegacyUserModeState.Key
      let generation: UUID
      let bundle: String
    }

    private struct RepeatOwner {
      let physical: PeekKey
      let bundle: String
      let target: ModifierRemapRuntime.Target?
    }

    private var observed: [PeekKey: Observation] = [:]
    private var held: [PeekKey: Route] = [:]
    private var prefixKeys: Set<KeyboardTriggers.Signature> = []
    private var pressedPrefixes: [PeekKey: (signature: KeyboardTriggers.Signature, bundle: String)] = [:]
    private var repeating: RepeatOwner?
    var isDraining: Bool { !held.isEmpty || !pressedPrefixes.isEmpty || !observed.isEmpty }
    var isInstalled: Bool { !routes.isEmpty || !forwarded.isEmpty }
    var observesForwardedPresses: Bool { !forwarded.isEmpty }

    mutating func replace(with approved: [String: Route], inactiveModes: [String: LegacyUserModeState.Key] = [:]) {
      cancelRepeat()
      observed.removeAll()
      inactive.removeAll()
      routes.removeAll()
      forwarded.removeAll()
      prefixKeys.removeAll()
      pressedPrefixes.removeAll()
      for (id, route) in approved where route.replacement != nil && route.keys.count == 1 {
        if route.suppressForwardedRepeats == true {
          forwarded[route.keys[0].signature] = route
          inactive[route.keys[0].signature] = inactiveModes[id]
          continue
        }
        if let keys = route.guardedPrecedingKeys { prefixKeys.formUnion(keys.map(\.signature)) }
        if let source = route.keys.first { routes[source.signature, default: []].append(route) }
      }
    }

    mutating func cancelRepeat() { repeating = nil }

    mutating func observeInactivePress(
      _ key: PeekKey,
      mode: LegacyUserModeState.Key,
      generation: UUID,
      bundle: String,
    ) {
      observed[key] = Observation(mode: mode, generation: generation, bundle: bundle)
    }

    mutating func observeForwardedPress(
      _ input: MachPortSystem.InterceptedEvent,
      bundle: String?,
      modeActivation: ((LegacyUserModeState.Key, Bool) -> UUID?)? = nil,
      eligible: @autoclosure () -> Bool,
    ) {
      guard let physical = PeekKey(input), let bundle,
            let signature = KeyboardTriggers.Signature(
              eventKeyCode: input.logicalKeyCode,
              flags: input.event.flags.rawValue,
            ),
            let route = forwarded[signature], route.matchesScope(bundle), eligible() else { return }

      if let mode = inactive[signature] {
        guard let generation = modeActivation?(mode, false) else { return }

        observeInactivePress(physical, mode: mode, generation: generation, bundle: bundle)
      } else {
        held[physical] = route
      }
    }

    mutating func lostStream() {
      cancelRepeat()
      held.removeAll()
      observed.removeAll()
      pressedPrefixes.removeAll()
    }

    mutating func discardPair(for input: MachPortSystem.InterceptedEvent) {
      cancelRepeat()
      if let key = PeekKey(input) {
        held.removeValue(forKey: key)
        observed.removeValue(forKey: key)
        pressedPrefixes.removeValue(forKey: key)
      }
    }

    @MainActor mutating func receive(
      _ input: MachPortSystem.InterceptedEvent, bundle: String?, secure: Bool,
      target: ModifierRemapRuntime.Target? = nil,
      modeActivation: ((LegacyUserModeState.Key, Bool) -> UUID?)? = nil,
      mayBegin: @autoclosure () -> Bool,
    ) -> Disposition {
      guard !secure else {
        lostStream()
        return .unhandled
      }

      if !input.isRepeat { cancelRepeat() }
      let event = input.event
      guard let physical = PeekKey(input) else { return .unhandled }

      if let owner = observed[physical], input.type == .keyUp || input.type == .keyDown {
        if input.type == .keyDown, input.isRepeat, event.type == .keyDown, owner.bundle == bundle,
           modeActivation?(owner.mode, false) == owner.generation { return .suppress }
        observed.removeValue(forKey: physical)
      }
      if input.type == .keyUp { return release(physical, event: event) }
      guard input.type == .keyDown else { return .unhandled }

      if input.isRepeat || event.getIntegerValueField(.keyboardEventAutorepeat) == 1 {
        return repeatDown(input, physical: physical, bundle: bundle, target: target)
      }
      return begin(physical, event: event, bundle: bundle, target: target, mayBegin: mayBegin)
    }

    private mutating func release(_ physical: PeekKey, event: CGEvent) -> Disposition {
      pressedPrefixes.removeValue(forKey: physical)
      guard let route = held.removeValue(forKey: physical), let replacement = route.replacement,
            event.type == .keyUp, route.suppressForwardedRepeats != true else { return .unhandled }

      write(replacement, to: event)
      return .forward(nil)
    }

    @MainActor private mutating func repeatDown(
      _ input: MachPortSystem.InterceptedEvent, physical: PeekKey, bundle: String?,
      target: ModifierRemapRuntime.Target?,
    ) -> Disposition {
      guard input.event.type == .keyDown, let key = held[physical]?.replacement else { return .unhandled }
      guard input.isRepeat, repeating?.physical == physical, repeating?.bundle == bundle,
            repeating?.target == target
      else {
        cancelRepeat()
        return .suppress
      }

      // v3 consumes the physical repeat and dispatches one tagged down, never a tap.
      let poster = MachPortSystem.KeyboardEventPoster(
        eventSource: input.eventSource,
        syntheticSignature: KeyboardActivation.syntheticSignature,
      )
      guard let repeatDown = try? poster.createEvent(
        keyCode: key.code,
        action: .down,
        flags: .init(rawValue: key.flags),
        isRepeat: true,
      ) else { return .suppress }

      return .dispatchRepeat(repeatDown)
    }

    private mutating func begin(
      _ physical: PeekKey, event: CGEvent, bundle: String?, target: ModifierRemapRuntime.Target?, mayBegin: () -> Bool,
    ) -> Disposition {
      if held[physical]?.dispatchesRepeat == true { return .suppress }
      held.removeValue(forKey: physical)
      guard event.type == .keyDown, let bundle, !bundle.isEmpty,
            let signature = KeyboardTriggers.Signature(
              eventKeyCode: event.getIntegerValueField(.keyboardEventKeycode),
              flags: event.flags.rawValue,
            ) else { return .unhandled }

      // A timed leader can stay down longer than the ordinary sequence timeout.
      if prefixKeys.contains(signature) { pressedPrefixes[physical] = (signature, bundle) }
      guard let matches = matchingRoutes(signature, bundle: bundle),
            matches.count == 1, let route = matches.first, let replacement = route.replacement,
            mayBegin() else { return .unhandled }

      if let keys = route.guardedPrecedingKeys, pressedPrefixes.values.contains(where: { prefix in
        prefix.bundle == bundle && keys.contains { $0.signature == prefix.signature }
      }) { return .unhandled }

      if route.dispatchesRepeat == true { repeating = .init(physical: physical, bundle: bundle, target: target) }
      held[physical] = route
      write(replacement, to: event)
      return .forward(route.replacementNotification)
    }

    private func matchingRoutes(_ signature: KeyboardTriggers.Signature, bundle: String) -> [Route]? {
      if let exact = routes[signature]?.filter({ $0.matchesScope(bundle) }), !exact.isEmpty { return exact }
      for fallback in signature.functionKeyFallbacks {
        if let matches = routes[fallback]?.filter({ $0.matchesScope(bundle) }), !matches.isEmpty { return matches }
      }
      return nil
    }

    private func write(_ key: Route.Key, to event: CGEvent) {
      event.setIntegerValueField(.keyboardEventKeycode, value: Int64(key.code))
      event.flags = CGEventFlags(rawValue: key.flags)
    }
  }
}
