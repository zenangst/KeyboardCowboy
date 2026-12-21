import AppKit
import Carbon
import MachPortSystem
import ModifierRemappingFeature

@MainActor
enum ModifierTapHoldProbe {
  private typealias Remap = ModifierRemapping

  private enum Failure: Error {
    case launchWithProbeScript, inputMonitoringUnavailable, accessibilityUnavailable, fixtureNotActive
    case fixtureDidNotBecomeKey(active: Bool)
    case releaseSourceAndHoldModifierBeforeStarting, ambiguousModifierFlags, ambiguousEscapeTransition, tapDisrupted
    case deliveryCheckFailed(stage: String, trace: String)
  }

  static func run(escapeSource: Bool = false) throws {
    guard Bundle.main.bundleIdentifier == "org.keyboardcowboy.modifier-tap-hold-probe" else {
      throw Failure.launchWithProbeScript
    }
    guard CGPreflightListenEventAccess() else { throw Failure.inputMonitoringUnavailable }
    guard CGPreflightPostEventAccess() else { throw Failure.accessibilityUnavailable }

    let modifier: Remap.Modifier = escapeSource ? .leftControl : .leftShift
    let source: Remap.Source = escapeSource ? .escape : .modifier(modifier)
    let escape = UInt16(kVK_Escape)
    guard let rule = Remap.Rule(
            source: source,
            tapKeyCode: escape,
            holdModifier: modifier,
            holdDuration: .milliseconds(350),
          ),
          let chordRule = Remap.Rule(
            source: source,
            tapKeyCode: escape,
            holdModifier: modifier,
            holdDuration: .seconds(3),
          )
    else {
      preconditionFailure("Probe rules must be valid")
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 420, height: 180),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false,
    )
    window.isReleasedWhenClosed = false
    window.title = "Keyboard Cowboy Modifier Probe"
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate()
    defer { window.close() }
    guard ModifierTapHoldProbe.wait(for: .seconds(4), until: {
      guard app.isActive else { return false }

      if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
      return window.isKeyWindow
    }) else { throw Failure.fixtureDidNotBecomeKey(active: app.isActive) }
    guard !CGEventSource.keyState(.hidSystemState, key: modifier.keyCode),
          !CGEventSource.keyState(.hidSystemState, key: escape)
    else {
      throw Failure.releaseSourceAndHoldModifierBeforeStarting
    }

    let probe = Observation(escapeSource: escapeSource, modifier: modifier, source: source, window: window)
    try probe.run(rule: rule, chordRule: chordRule)
  }

  static func wait(for duration: Duration, until ready: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + duration
    while !ready(), ContinuousClock.now < deadline {
      if let event = NSApp.nextEvent(
        matching: .any,
        until: Date(timeIntervalSinceNow: 0.01),
        inMode: .default,
        dequeue: true,
      ) {
        NSApp.sendEvent(event)
      }
    }
    return ready()
  }
}

extension ModifierTapHoldProbe {
  @MainActor private final class Observation {
    let app = NSApplication.shared
    let window: NSWindow
    let escapeSource: Bool
    let modifier: Remap.Modifier
    let source: Remap.Source
    let sourceLabel: String
    let holdLabel: String
    let escape = UInt16(kVK_Escape)
    let letter = UInt16(kVK_ANSI_A)
    let signature = Int64.random(in: 1 ..< Int64.max - 1)
    let poster: MachPortSystem.KeyboardEventPoster
    var session = Remap.Session()
    var delivery = Remap.OutputDelivery()
    var delivered: [Remap.Event] = []
    var logicalShift = false
    var physicalShift = false
    var flags: CGEventFlags = []
    var failure: (any Error)?
    let start = ContinuousClock.now
    var trace: [String] = []
    var checkingChord = false
    var committedBeforeDeadline = false
    var shiftedLetters: [Remap.Event.Phase] = []

    init(escapeSource: Bool, modifier: Remap.Modifier, source: Remap.Source, window: NSWindow) {
      self.escapeSource = escapeSource
      self.modifier = modifier
      self.source = source
      self.window = window
      sourceLabel = escapeSource ? "Escape or Caps Lock mapped to Escape" : "Left Shift"
      holdLabel = escapeSource ? "Control" : "Shift"
      poster = MachPortSystem.KeyboardEventPoster(eventSource: nil, syntheticSignature: signature)
    }

    func record(_ entry: String) {
      if trace.count < 24 { trace.append(entry) }
    }

    func deliveryFailure(_ stage: String) -> Failure {
      .deliveryCheckFailed(stage: stage, trace: trace.isEmpty ? "no probe edges" : trace.joined(separator: "; "))
    }

    func describe(_ key: UInt16, phase: Remap.Event.Phase) -> String {
      "\(key == escape ? "Escape" : holdLabel) \(phase)"
    }

    func observe(_ event: NSEvent) -> NSEvent? {
      if event.keyCode == escape || event.keyCode == modifier.keyCode {
        record("window \(event.keyCode == escape ? "Escape" : holdLabel) type=\(event.type.rawValue)")
      }
      if checkingChord, event.keyCode == letter, event.type == .keyDown || event.type == .keyUp {
        let modified = event.modifierFlags.contains(escapeSource ? .control : .shift)
        record("window A type=\(event.type.rawValue) modified=\(modified)")
        if modified, shiftedLetters.count < 3 {
          shiftedLetters.append(event.type == .keyUp ? .up : event.isARepeat ? .repeated : .down)
        } else {
          failure = deliveryFailure("\(holdLabel)+A flags")
        }
      }
      return event
    }

    func submit(_ event: Remap.Event) throws {
      let isModifier = event.keyCode == modifier.keyCode
      let nextShift = isModifier ? event.phase == .down : logicalShift
      // An owed modifier release must still be submitted after focus loss.
      guard isModifier && event.phase == .up || (app.isActive && window.isKeyWindow) else {
        throw Failure.fixtureNotActive
      }
      guard let projected = modifier.replacingPressedState(in: flags, with: nextShift) else {
        throw Failure.ambiguousModifierFlags
      }

      // Post after HID ingress: these are replacements for session-level events.
      try poster.post(
        keyCode: event.keyCode,
        action: event.phase == .up ? .up : .down,
        flags: projected,
        tapLocation: .cgSessionEventTap,
      )
      record("submitted \(describe(event.keyCode, phase: event.phase))")
      logicalShift = nextShift
    }

    func intercept(_ input: MachPortSystem.InterceptedEvent) -> MachPortSystem.EventDisposition {
      guard app.isActive, window.isKeyWindow else {
        failure = Failure.fixtureNotActive
        return .passThrough
      }
      guard failure == nil, let code = UInt16(exactly: input.keyCode) else { return .passThrough }

      let rawFlags = input.event.flags
      guard modifier.replacingPressedState(in: rawFlags, with: logicalShift) != nil else {
        failure = Failure.ambiguousModifierFlags
        return .passThrough
      }

      flags = rawFlags
      guard let event = transition(input, code: code) else { return .passThrough }

      if code == source.keyCode {
        physicalShift = event.phase != .up
        record("physical \(describe(code, phase: event.phase))")
      }
      let time = start.duration(to: .now)
      let wasPending = session.holdDeadline.map { time < $0 } ?? false
      let decision = session.receive(event, at: time)
      if checkingChord, code == letter, event.phase == .down {
        committedBeforeDeadline = wasPending && decision.output.contains(.init(keyCode: modifier.keyCode, phase: .down))
      }
      do {
        try delivery.send(decision.output, using: submit)
      } catch {
        failure = error
        return .passThrough
      }
      if !decision.forwardsInput { return .suppress }
      // Only the disposable fixture's events are eligible for rewriting.
      if let projected = modifier.replacingPressedState(in: flags, with: logicalShift) {
        input.event.flags = projected
      }
      return .passThrough
    }

    func transition(_ input: MachPortSystem.InterceptedEvent, code: UInt16) -> Remap.Event? {
      if input.type == .flagsChanged {
        if escapeSource, code == escape {
          failure = Failure.ambiguousEscapeTransition
          return nil
        }
        return Remap.Modifier.transition(keyCode: code, flags: flags)
      }
      return .init(keyCode: code, phase: input.isRepeat ? .repeated : input.type == .keyUp ? .up : .down)
    }

    func witness(_ input: MachPortSystem.InterceptedEvent) -> MachPortSystem.EventDisposition {
      guard input.keyCode == Int64(escape) || input.keyCode == Int64(modifier.keyCode) else { return .passThrough }

      let tagged = input.event.getIntegerValueField(.eventSourceUserData) == signature
      record(
        """
        witness \(tagged ? "tagged" : "untagged") \(input.keyCode == Int64(escape) ? "Escape" : holdLabel) \
        type=\(input.type.rawValue)
        """,
      )
      guard tagged else { return .passThrough }

      let isModifier = input.type == .flagsChanged && input.keyCode == Int64(modifier.keyCode)
      if isModifier, let transition = Remap.Modifier.transition(keyCode: modifier.keyCode, flags: input.event.flags) {
        delivered.append(transition)
      } else if input.keyCode == Int64(escape), input.type == .keyDown || input.type == .keyUp {
        delivered.append(.init(keyCode: escape, phase: input.type == .keyDown ? .down : .up))
      }
      return .passThrough
    }

    func run(rule: Remap.Rule, chordRule: Remap.Rule) throws {
      let localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged], handler: observe)
      defer { if let localMonitor { NSEvent.removeMonitor(localMonitor) } }

      let tap = MachPortSystem.EventTap(syntheticSignature: signature, handler: intercept) { _ in
        self.failure = Failure.tapDisrupted
      }
      // Independent downstream observation distinguishes submission from delivery
      // and leaves the primary tap's synthetic-event bypass intact.
      let witness = MachPortSystem.EventTap(
        configuration: .init(placement: .tailAppendEventTap), syntheticSignature: signature + 1,
        handler: witness,
      ) { _ in self.failure = Failure.tapDisrupted }

      defer {
        tap.stop()
        _ = session.reset()
        do {
          try delivery.recover(using: submit)
        } catch {
          ModifierFlagsProbe
            .say(
              """
              Cleanup could not submit release. Release the source and press and release \(holdLabel) before continuing.
              """,
            )
        }
        witness.stop()
      }
      try tap.start()
      try witness.start()
      _ = session.updateRule(rule)
      try checkDelivery(chordRule: chordRule)
    }

    func awaitEdges(_ count: Int, stage: String) throws {
      let ready = ModifierTapHoldProbe.wait(for: .seconds(20)) {
        guard failure == nil, app.isActive, window.isKeyWindow else { return true }

        do {
          try delivery.send(session.advance(to: start.duration(to: .now)), using: submit)
        } catch { failure = error }
        return delivered.count >= count || failure != nil
      }
      if let failure { throw failure }
      guard app.isActive, window.isKeyWindow else { throw Failure.fixtureNotActive }
      guard ready, delivered.count >= count else { throw deliveryFailure(stage) }
    }

    func checkDelivery(chordRule: Remap.Rule) throws {
      let tapPair: [Remap.Event] = [.init(keyCode: escape, phase: .down), .init(keyCode: escape, phase: .up)]
      let shiftDown = Remap.Event(keyCode: modifier.keyCode, phase: .down)
      let shiftUp = Remap.Event(keyCode: modifier.keyCode, phase: .up)

      ModifierFlagsProbe.say("Probe ready. Tap \(sourceLabel) once, quickly, then wait.")
      try awaitEdges(2, stage: "Escape tap")
      guard delivered == tapPair, !physicalShift else { throw deliveryFailure("Escape tap") }

      ModifierFlagsProbe.say("Escape received. Hold \(sourceLabel) until told to release it.")
      try awaitEdges(3, stage: "Modifier hold")
      guard delivered == tapPair + [shiftDown], physicalShift else { throw deliveryFailure("Modifier hold") }

      try delivery.send(session.updateRule(nil), using: submit)
      try awaitEdges(4, stage: "Disable cleanup")
      guard delivered == tapPair + [shiftDown, shiftUp], physicalShift, !logicalShift else {
        throw deliveryFailure("Disable cleanup")
      }

      ModifierFlagsProbe.say("Remapping disabled and \(holdLabel) released logically. Release the source key now.")
      guard ModifierTapHoldProbe.wait(for: .seconds(20), until: { !physicalShift || failure != nil }) else {
        throw deliveryFailure("Physical release")
      }

      if let failure { throw failure }
      guard app.isActive, window.isKeyWindow else { throw Failure.fixtureNotActive }
      guard delivered == tapPair + [shiftDown, shiftUp],
            !physicalShift else { throw deliveryFailure("Physical release") }

      trace.removeAll(keepingCapacity: true)
      checkingChord = true
      _ = session.updateRule(chordRule)
      ModifierFlagsProbe.say("Hold \(sourceLabel), tap A right away, then release the source.")
      let completedChord = ModifierTapHoldProbe.wait(for: .seconds(20)) {
        failure != nil || !app.isActive || !window.isKeyWindow
          || (shiftedLetters.count >= 2 && delivered.count >= 6 && !physicalShift)
      }
      if let failure { throw failure }
      guard app.isActive, window.isKeyWindow else { throw Failure.fixtureNotActive }
      guard completedChord, committedBeforeDeadline, shiftedLetters == [.down, .up],
            delivered == tapPair + [shiftDown, shiftUp, shiftDown, shiftUp], !logicalShift
      else {
        throw deliveryFailure("Early \(holdLabel)+A chord")
      }

      print(
        """
        Observed one Escape pair, logical \(holdLabel) cleanup before physical release, and one modified A pair from \
        an early chord.
        """,
      )
    }
  }
}
