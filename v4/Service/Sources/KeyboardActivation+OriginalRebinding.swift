import Commands
import Configuration
import CoreGraphics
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
    private var held: [PeekKey: Route] = [:]
    private var prefixKeys: Set<KeyboardTriggers.Signature> = []
    private var pressedPrefixes: [PeekKey: (signature: KeyboardTriggers.Signature, bundle: String)] = [:]
    private var repeating: (physical: PeekKey, bundle: String)?
    var isDraining: Bool { !held.isEmpty || !pressedPrefixes.isEmpty }
    var isInstalled: Bool { !routes.isEmpty || !forwarded.isEmpty }
    var observesForwardedPresses: Bool { !forwarded.isEmpty }

    mutating func replace(with approved: [String: Route]) {
      cancelRepeat()
      routes.removeAll()
      forwarded.removeAll()
      prefixKeys.removeAll()
      pressedPrefixes.removeAll()
      for route in approved.values where route.replacement != nil && route.keys.count == 1 {
        if route.suppressForwardedRepeats == true {
          forwarded[route.keys[0].signature] = route
          continue
        }
        if let keys = route.guardedPrecedingKeys { prefixKeys.formUnion(keys.map(\.signature)) }
        if let source = route.keys.first { routes[source.signature, default: []].append(route) }
      }
    }

    mutating func cancelRepeat() { repeating = nil }

    mutating func observeForwardedPress(_ input: MachPortSystem.InterceptedEvent, bundle: String?, eligible: @autoclosure () -> Bool) {
      guard let physical = PeekKey(input), let bundle,
            let signature = KeyboardTriggers.Signature(eventKeyCode: input.logicalKeyCode, flags: input.event.flags.rawValue),
            let route = forwarded[signature], route.matchesScope(bundle), eligible() else { return }

      held[physical] = route
    }

    mutating func lostStream() {
      cancelRepeat()
      held.removeAll()
      pressedPrefixes.removeAll()
    }

    mutating func discardPair(for input: MachPortSystem.InterceptedEvent) {
      cancelRepeat()
      if let key = PeekKey(input) {
        held.removeValue(forKey: key)
        pressedPrefixes.removeValue(forKey: key)
      }
    }

    @MainActor mutating func receive(
      _ input: MachPortSystem.InterceptedEvent, bundle: String?, secure: Bool, mayBegin: @autoclosure () -> Bool,
    ) -> Disposition {
      guard !secure else {
        lostStream()
        return .unhandled
      }

      if !input.isRepeat { cancelRepeat() }
      let event = input.event
      guard let physical = PeekKey(input) else { return .unhandled }

      if input.type == .keyUp { pressedPrefixes.removeValue(forKey: physical) }
      if input.type == .keyUp, let route = held.removeValue(forKey: physical), let replacement = route.replacement {
        guard event.type == .keyUp else { return .unhandled }

        if route.suppressForwardedRepeats == true { return .unhandled }

        write(replacement, to: event)
        return .forward(nil)
      }
      guard input.type == .keyDown else { return .unhandled }

      if input.isRepeat || event.getIntegerValueField(.keyboardEventAutorepeat) == 1 {
        guard event.type == .keyDown, let key = held[physical]?.replacement else { return .unhandled }
        guard input.isRepeat, repeating?.physical == physical, repeating?.bundle == bundle else {
          cancelRepeat()
          return .suppress
        }

        // v3 consumes the physical repeat and dispatches one tagged down, never a tap.
        let poster = MachPortSystem.KeyboardEventPoster(eventSource: input.eventSource, syntheticSignature: KeyboardActivation.syntheticSignature)
        guard let repeatDown = try? poster.createEvent(keyCode: key.code, action: .down, flags: .init(rawValue: key.flags), isRepeat: true) else { return .suppress }

        return .dispatchRepeat(repeatDown)
      }

      if held[physical]?.dispatchesRepeat == true { return .suppress }
      held.removeValue(forKey: physical)
      guard event.type == .keyDown, let bundle, !bundle.isEmpty,
            let signature = KeyboardTriggers.Signature(eventKeyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags.rawValue) else { return .unhandled }

      // A timed leader can stay down longer than the ordinary sequence timeout.
      if prefixKeys.contains(signature) { pressedPrefixes[physical] = (signature, bundle) }
      guard let matches = matchingRoutes(signature, bundle: bundle),
            matches.count == 1, let route = matches.first, let replacement = route.replacement, mayBegin() else { return .unhandled }

      if let keys = route.guardedPrecedingKeys, pressedPrefixes.values.contains(where: { prefix in
        prefix.bundle == bundle && keys.contains { $0.signature == prefix.signature }
      }) { return .unhandled }

      if route.dispatchesRepeat == true { repeating = (physical, bundle) }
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
