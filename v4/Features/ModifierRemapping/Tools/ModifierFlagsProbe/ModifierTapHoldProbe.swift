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
    case releaseShiftAndEscapeBeforeStarting, ambiguousShiftFlags, tapDisrupted
    case tapWasNotDelivered, holdWasNotDelivered, cleanupWasNotDelivered, physicalReleaseNotObserved
  }

  static func run() throws {
    guard Bundle.main.bundleIdentifier == "org.keyboardcowboy.modifier-tap-hold-probe" else {
      throw Failure.launchWithProbeScript
    }
    guard CGPreflightListenEventAccess() else { throw Failure.inputMonitoringUnavailable }
    guard CGPreflightPostEventAccess() else { throw Failure.accessibilityUnavailable }
    let modifier = Remap.Modifier.leftShift
    let escape = UInt16(kVK_Escape)
    guard let rule = Remap.Rule(modifier: modifier, tapKeyCode: escape, holdDuration: .milliseconds(350)) else { return }

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 180),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Keyboard Cowboy Modifier Probe"
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate()
    defer { window.close() }
    guard wait(for: .seconds(4), until: {
      guard app.isActive else { return false }
      if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
      return window.isKeyWindow
    }) else { throw Failure.fixtureDidNotBecomeKey(active: app.isActive) }
    guard !CGEventSource.keyState(.hidSystemState, key: modifier.keyCode),
          !CGEventSource.keyState(.hidSystemState, key: escape) else { throw Failure.releaseShiftAndEscapeBeforeStarting }

    let signature = Int64.random(in: 1 ..< Int64.max - 1)
    let poster = MachPortSystem.KeyboardEventPoster(eventSource: nil, syntheticSignature: signature)
    var session = Remap.Session()
    var delivery = Remap.OutputDelivery()
    var delivered: [Remap.Event] = []
    var logicalShift = false
    var physicalShift = false
    var flags: CGEventFlags = []
    var failure: (any Error)?
    let start = ContinuousClock.now

    func submit(_ event: Remap.Event) throws {
      let isModifier = event.keyCode == modifier.keyCode
      let nextShift = isModifier ? event.phase == .down : logicalShift
      // An owed modifier release must still be submitted after focus loss.
      guard isModifier && event.phase == .up || (app.isActive && window.isKeyWindow) else {
        throw Failure.fixtureNotActive
      }
      guard let projected = modifier.replacingPressedState(in: flags, with: nextShift) else {
        throw Failure.ambiguousShiftFlags
      }
      // Post after HID ingress: these are replacements for session-level events.
      try poster.post(keyCode: event.keyCode, action: event.phase == .up ? .up : .down,
                      flags: projected, tapLocation: .cgSessionEventTap)
      logicalShift = nextShift
    }

    let tap = MachPortSystem.EventTap(syntheticSignature: signature) { input in
      guard app.isActive && window.isKeyWindow else {
        failure = Failure.fixtureNotActive
        return .passThrough
      }
      guard failure == nil, let code = UInt16(exactly: input.keyCode) else { return .passThrough }
      let rawFlags = input.event.flags
      guard modifier.replacingPressedState(in: rawFlags, with: logicalShift) != nil else {
        failure = Failure.ambiguousShiftFlags
        return .passThrough
      }
      flags = rawFlags
      let event: Remap.Event
      if input.type == .flagsChanged {
        guard let transition = Remap.Modifier.transition(keyCode: code, flags: flags) else { return .passThrough }
        event = transition
        if code == modifier.keyCode { physicalShift = event.phase == .down }
      } else {
        event = .init(keyCode: code, phase: input.isRepeat ? .repeated : input.type == .keyUp ? .up : .down)
      }
      let decision = session.receive(event, at: start.duration(to: .now))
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
    } onDisruption: { _ in failure = Failure.tapDisrupted }

    // Independent downstream observation distinguishes submission from delivery
    // and leaves the primary tap's synthetic-event bypass intact.
    let witness = MachPortSystem.EventTap(
      configuration: .init(placement: .tailAppendEventTap), syntheticSignature: signature + 1,
    ) { input in
      guard input.event.getIntegerValueField(.eventSourceUserData) == signature else { return .passThrough }
      if input.type == .flagsChanged, input.keyCode == Int64(modifier.keyCode),
         let transition = Remap.Modifier.transition(keyCode: modifier.keyCode, flags: input.event.flags) {
        delivered.append(transition)
      } else if input.keyCode == Int64(escape), input.type == .keyDown || input.type == .keyUp {
        delivered.append(.init(keyCode: escape, phase: input.type == .keyDown ? .down : .up))
      }
      return .passThrough
    } onDisruption: { _ in failure = Failure.tapDisrupted }

    defer {
      tap.stop()
      _ = session.reset()
      do { try delivery.recover(using: submit) }
      catch { ModifierFlagsProbe.say("Cleanup could not submit release. Release Shift physically before continuing.") }
      witness.stop()
    }
    try tap.start()
    try witness.start()
    _ = session.updateRule(rule)
    let tapPair: [Remap.Event] = [.init(keyCode: escape, phase: .down), .init(keyCode: escape, phase: .up)]
    let shiftDown = Remap.Event(keyCode: modifier.keyCode, phase: .down)
    let shiftUp = Remap.Event(keyCode: modifier.keyCode, phase: .up)

    func awaitEdges(_ count: Int, failure onTimeout: Failure) throws {
      let ready = wait(for: .seconds(20)) {
        guard failure == nil, app.isActive && window.isKeyWindow else { return true }
        do { try delivery.send(session.advance(to: start.duration(to: .now)), using: submit) }
        catch { failure = error }
        return delivered.count >= count || failure != nil
      }
      if let failure { throw failure }
      guard app.isActive && window.isKeyWindow else { throw Failure.fixtureNotActive }
      guard ready && delivered.count >= count else { throw onTimeout }
    }

    ModifierFlagsProbe.say("Probe ready. Tap Left Shift once, quickly, then wait.")
    try awaitEdges(2, failure: .tapWasNotDelivered)
    guard delivered == tapPair, !physicalShift else { throw Failure.tapWasNotDelivered }

    ModifierFlagsProbe.say("Escape received. Hold Left Shift until told to release it.")
    try awaitEdges(3, failure: .holdWasNotDelivered)
    guard delivered == tapPair + [shiftDown], physicalShift else { throw Failure.holdWasNotDelivered }

    try delivery.send(session.updateRule(nil), using: submit)
    try awaitEdges(4, failure: .cleanupWasNotDelivered)
    guard delivered == tapPair + [shiftDown, shiftUp], physicalShift, !logicalShift else { throw Failure.cleanupWasNotDelivered }

    ModifierFlagsProbe.say("Remapping disabled and Shift released logically. Release Left Shift now.")
    guard wait(for: .seconds(20), until: { !physicalShift || failure != nil }) else { throw Failure.physicalReleaseNotObserved }
    if let failure { throw failure }
    guard delivered == tapPair + [shiftDown, shiftUp], !physicalShift else { throw Failure.cleanupWasNotDelivered }
    print("Observed exactly one Escape pair and a balanced Shift hold. The logical Shift release preceded physical release.")
  }

  private static func wait(for duration: Duration, until ready: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + duration
    while !ready(), ContinuousClock.now < deadline {
      if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
      }
    }
    return ready()
  }
}
