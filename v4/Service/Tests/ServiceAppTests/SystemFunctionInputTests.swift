import AppKit
import Carbon
import IOKit.hidsystem
import KeyboardTriggers
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct SystemFunctionInputTests {
  @MainActor private final class Stream {
    var state = SystemFunctionInput()
    var escape = ModifierRemapInput()
    var delivery = ModifierRemapping.OutputDelivery()
    let router = MachPortSystem.EventRouter(syntheticSignature: 123)
    var matcher = KeyboardActivation.MatchingSession(rules: [])
    var pid: pid_t = 42
    var matches: [String] = []
    var observed: [(Int64, KeyboardTriggers.Signature)] = []
    struct Emission {
      let key: UInt16
      let type: CGEventType
      let flags: CGEventFlags
    }

    var emitted: [Emission] = []
    var eligible = true

    init() { state.rule = .init() }

    func emit(_ key: UInt16, _ type: CGEventType, _ flags: CGEventFlags, _: CGEventTapProxy?) {
      emitted.append(Emission(key: key, type: type, flags: flags))
    }

    func deliver(_ event: CGEvent) -> CGEvent? {
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      return router.route(event, type: event.type) { input in
        var forwards = true
        let pass = KeyboardActivation.route(input) { raw in
          do {
            if let pass = try state.route(raw, eligible: eligible, emit: emit) { return pass }
            guard escape.session.rule != nil else { return true }

            return escape.route(raw, at: .zero, delivery: &delivery) { _, _ in Issue.record("Unexpected Control edge") }
              .forwards
          } catch { Issue.record(error); return false }
        } afterRemap: { raw in
          if raw.event.type == .flagsChanged { matcher.modifiersChanged(flags: raw.event.flags.rawValue) }
          return nil
        } match: { raw in
          guard !state.forwardingContinuation, let signature = KeyboardActivation.signature(for: raw) else { return }

          #expect(raw.event === event)
          observed.append((raw.keyCode, signature))
          let decision = matcher.decide(signature, at: .zero, pid: pid, bundleID: nil)
          if case let .exact(id) = decision.match { matches.append(id) }
          do {
            forwards = try state.finishMatch(raw, forwards: decision.disposition == .passThrough, emit: emit)
          } catch { Issue.record(error) }
        }
        return pass && forwards ? .passThrough : .suppress
      }
    }

    func key(
      _ code: Int,
      _ type: CGEventType,
      repeat repeating: Bool = false,
      flags: CGEventFlags = .maskNonCoalesced,
      milliseconds: Int = 0,
    ) throws -> CGEvent {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
      event.type = type
      event.flags = flags
      event.timestamp = UInt64(milliseconds) * 1_000_000
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return event
    }
  }
}

extension SystemFunctionInputTests {
  @Test(arguments: [false, true])
  func `retained global sequence ends on native or translated Fn release`(tab: Bool) throws {
    let stream = Stream()
    let fn = CGEventFlags.maskSecondaryFn
    func chord(_ code: Int) -> KeyboardTriggers.Signature { .init(keyCode: UInt16(code), flags: fn.rawValue) }
    stream.matcher = .init(rules: [
      .init(
        workflowID: "first",
        signature: chord(kVK_ANSI_A),
        continuation: [chord(kVK_ANSI_G)],
        retainWhileModifierHeld: true,
      ),
      .init(
        workflowID: "second",
        signature: chord(kVK_ANSI_A),
        continuation: [chord(kVK_ANSI_X)],
        retainWhileModifierHeld: true,
      ),
      .init(workflowID: "root", signature: .init(keyCode: UInt16(kVK_ANSI_X), flags: 0)),
    ])
    let heldFlags: CGEventFlags = tab ? .maskNonCoalesced : [.maskSecondaryFn, .maskNonCoalesced]
    _ = try stream.deliver(stream.key(tab ? kVK_Tab : kVK_Function, tab ? .keyDown : .flagsChanged, flags: heldFlags))
    for code in [kVK_ANSI_A, kVK_ANSI_G, kVK_ANSI_X] {
      if code == kVK_ANSI_X { stream.pid += 1 }
      _ = try stream.deliver(stream.key(code, .keyDown, flags: heldFlags))
      _ = try stream.deliver(stream.key(code, .keyUp, flags: heldFlags))
    }
    #expect(stream.matcher.pendingChordCount == 1)
    _ = try stream.deliver(stream.key(tab ? kVK_Tab : kVK_Function, tab ? .keyUp : .flagsChanged))
    #expect(stream.matcher.pendingChordCount == 0)
    _ = try stream.deliver(stream.key(kVK_ANSI_X, .keyDown))
    #expect(stream.matches == ["first", "second", "root"])
  }

  @Test(arguments: [false, true])
  func `callback preserves identity and translated pairs in either release order`(releaseTabFirst: Bool) throws {
    let stream = Stream()
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    let down = try stream.key(kVK_Return, .keyDown)
    #expect(stream.deliver(down) === down)
    #expect(down.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_KeypadEnter)
    #expect(down.flags == [.maskNonCoalesced, .maskNumericPad, .maskSecondaryFn])
    #expect(stream.observed.count == 1 && stream.observed[0].0 == kVK_Return)
    #expect(stream.observed[0].1.keyCode == kVK_ANSI_KeypadEnter)
    #expect(stream.observed[0].1.flags == CGEventFlags.maskSecondaryFn.rawValue)
    let tabUp = try stream.key(kVK_Tab, .keyUp)
    if releaseTabFirst { #expect(stream.deliver(tabUp) === tabUp) }
    for type in [CGEventType.keyDown, .keyUp] {
      let edge = try stream.key(kVK_Return, type, repeat: type == .keyDown)
      #expect(stream.deliver(edge) === edge)
      #expect(edge.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_KeypadEnter)
      #expect(edge.flags.contains(.maskSecondaryFn) == !releaseTabFirst)
      #expect(edge.flags.contains(.maskNumericPad))
    }
    if !releaseTabFirst { #expect(stream.deliver(tabUp) === tabUp) }
    #expect(tabUp.type == .flagsChanged && tabUp.getIntegerValueField(.keyboardEventKeycode) == kVK_Function)
    #expect(!tabUp.flags.contains(.maskSecondaryFn))
    #expect(!stream.state.awaitsRelease && stream.observed.count == 1)
  }

  @Test(arguments: [false, true], [kVK_ANSI_D, kVK_ANSI_E])
  func `only matching workflows consume Fn chords`(match: Bool, code: Int) throws {
    let stream = Stream()
    if match {
      stream.matcher = .init(
        rules: [
          .init(
            workflowID: "consume",
            signature: .init(
              keyCode: UInt16(code),
              flags: CGEventFlags.maskSecondaryFn.rawValue,
            ),
            passthrough: false,
          ),
        ],
      )
    }
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    #expect(try (stream.deliver(stream.key(code, .keyDown)) == nil) == match)
    #expect(try (stream.deliver(stream.key(code, .keyDown, repeat: true)) == nil) == match)
    #expect(try (stream.deliver(stream.key(code, .keyUp)) == nil) == match)
    #expect(stream.observed.count == 1)
  }

  @Test func `Tab adds Fn in every order with Command and Shift`() throws {
    let command = (kVK_Command, CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICELCMDKEYMASK))
    let shift = (kVK_Shift, CGEventFlags.maskShift.rawValue | UInt64(NX_DEVICELSHIFTKEYMASK))
    for modifiers in [[command, shift], [shift, command]] {
      for position in 0 ... 2 {
        let stream = Stream()
        var order = modifiers
        order.insert((kVK_Tab, 0), at: position)
        var flags = CGEventFlags.maskNonCoalesced
        for (code, mask) in order {
          flags.formUnion(.init(rawValue: mask))
          let result = try stream.deliver(stream.key(code, code == kVK_Tab ? .keyDown : .flagsChanged, flags: flags))
          if code == kVK_Tab { #expect(result == nil) }
        }
        let equals = try stream.key(kVK_ANSI_Equal, .keyDown, flags: flags)
        _ = stream.deliver(equals)
        #expect(equals.flags == flags.union(.maskSecondaryFn))
        _ = try stream.deliver(stream.key(kVK_ANSI_Equal, .keyUp, flags: flags))
        _ = try stream.deliver(stream.key(kVK_Tab, .keyUp, flags: flags))
        #expect(!stream.state.awaitsRelease)
      }
    }
  }

  @Test func `quick combined modifier Tab preserves the app switcher and respects restricted presets`() throws {
    let stream = Stream()
    let flags = CGEventFlags(
      rawValue: CGEventFlags([.maskNonCoalesced, .maskCommand, .maskShift]).rawValue |
        UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICELSHIFTKEYMASK),
    )
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown, flags: flags)) == nil)
    let up = try stream.key(kVK_Tab, .keyUp, flags: flags, milliseconds: 50)
    #expect(stream.deliver(up) === up)
    #expect(stream.emitted.last?.key == UInt16(kVK_Tab) && stream.emitted.last?.flags == flags && up.flags == flags)
    stream.state.rule?.sourceFlags = [CGEventFlags.maskNonCoalesced.rawValue]
    let down = try stream.key(kVK_Tab, .keyDown, flags: flags)
    #expect(stream.deliver(down) === down)
  }

  @Test func `standalone hold tap replay and physical Fn overlap balance modifier edges`() throws {
    let stream = Stream()
    for rawFlags in ModifierRemapping.Document.legacyTabFlags {
      #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown, flags: .init(rawValue: rawFlags))) == nil)
      let up = try stream.key(kVK_Tab, .keyUp, milliseconds: 125)
      #expect(stream.deliver(up) === up)
      #expect(up.type == .keyUp && stream.emitted.last?.type == .keyDown)
    }
    let excluded = try stream.key(kVK_Tab, .keyDown, flags: [.maskNonCoalesced, .maskCommand])
    #expect(stream.deliver(excluded) === excluded)
    _ = try stream.deliver(stream.key(kVK_Tab, .keyUp))
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    try stream.state.advance(at: 115_000_000, emit: stream.emit)
    #expect(stream.emitted.last?.key == UInt16(kVK_Function) && stream.emitted.last?.type == .flagsChanged)
    let shift = try stream.key(kVK_Shift, .flagsChanged, flags: [.maskShift, .maskNonCoalesced])
    #expect(stream.deliver(shift) === shift && shift.flags.contains(.maskSecondaryFn))
    #expect(try stream.deliver(stream.key(kVK_Function, .flagsChanged, flags: .maskSecondaryFn)) == nil)
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyUp)) == nil)
    let nativeRelease = try stream.key(kVK_Function, .flagsChanged)
    #expect(stream.deliver(nativeRelease) === nativeRelease && !nativeRelease.flags.contains(.maskSecondaryFn))
  }
}

extension SystemFunctionInputTests {
  @Test
  func `auxiliary controls use their subtype and never interpret arbitrary zero fields as a virtual key`() throws {
    let stream = Stream()
    func aux(_ code: Int32, _ state: Int32, subtype: Int16 = 8, repeat repeating: Bool = false) throws -> CGEvent {
      try #require(NSEvent.otherEvent(
        with: .systemDefined,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        subtype: subtype,
        data1: Int(code << 16 | state << 8) | (repeating ? 1 : 0),
        data2: 0,
      )?.cgEvent)
    }
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    for event in try [aux(NX_KEYTYPE_EJECT, NX_KEYDOWN), aux(NX_KEYTYPE_PLAY, NX_KEYDOWN, subtype: 1)] {
      #expect(stream.deliver(event) === event && event.type.rawValue == NSEvent.EventType.systemDefined.rawValue)
    }
    for (state, repeating) in [(NX_KEYDOWN, false), (NX_KEYDOWN, true), (NX_KEYUP, false)] {
      let event = try aux(NX_KEYTYPE_PLAY, state, repeat: repeating)
      #expect(stream.deliver(event) === event)
      #expect(event.type == (state == NX_KEYUP ? .keyUp : .keyDown))
      #expect(event.getIntegerValueField(.keyboardEventKeycode) == kVK_F8)
      #expect(event.getIntegerValueField(.keyboardEventAutorepeat) == (repeating ? 1 : 0))
    }
    for code in [96, 71] {
      let keyboard = try stream.key(code, .keyDown)
      #expect(stream.deliver(keyboard) === keyboard && keyboard
        .getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_A)
      _ = try stream.deliver(stream.key(code, .keyUp))
    }
  }

  @Test func `cancel releases only delivered outputs and drains the original physical releases`() throws {
    let stream = Stream()
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    let down = try stream.key(kVK_RightArrow, .keyDown)
    #expect(stream.deliver(down) === down && down.getIntegerValueField(.keyboardEventKeycode) == kVK_End)
    let overlapping = try stream.key(kVK_End, .keyDown)
    #expect(stream.deliver(overlapping) == nil)
    try stream.state.cancel(emit: stream.emit)
    try stream.state.releasePairs(includeUntranslated: true, emit: stream.emit)
    stream.eligible = false
    #expect(stream.emitted.filter { $0.key == kVK_End && $0.type == .keyUp }.count == 1)
    for key in [kVK_End, kVK_RightArrow, kVK_Tab] { #expect(try stream.deliver(stream.key(key, .keyUp)) == nil) }
    #expect(!stream.state.awaitsRelease)
    let plain = try stream.key(kVK_RightArrow, .keyDown)
    #expect(stream.deliver(plain) === plain && plain.getIntegerValueField(.keyboardEventKeycode) == kVK_RightArrow)
    #expect(!plain.flags.contains(.maskSecondaryFn))
  }

  @Test func `each legacy keyboard code returns its one-step translation downstream`() throws {
    let stream = Stream()
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    let rule = try #require(stream.state.rule)
    for (source, output) in rule.functionTranslations {
      let physical = try #require(UInt16(source))
      for type in [CGEventType.keyDown, .keyUp] {
        let edge = try stream.key(Int(physical), type)
        #expect(stream.deliver(edge) === edge)
        #expect(edge.getIntegerValueField(.keyboardEventKeycode) == Int64(output))
        #expect(edge.flags == rule.decorated(keyCode: physical, flags: .maskNonCoalesced).flags)
      }
    }
  }

  @Test func `observing a chord forwards its original event and consuming a tap does not replay it`() throws {
    let stream = Stream()
    stream.matcher = .init(rules: [
      .init(
        workflowID: "observe",
        signature: .init(keyCode: UInt16(kVK_ANSI_D), flags: CGEventFlags.maskSecondaryFn.rawValue),
        passthrough: true,
      ),
      .init(workflowID: "tap", signature: .init(keyCode: UInt16(kVK_Tab), flags: 0), passthrough: false),
    ])
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyUp)) == nil)
    #expect(stream.emitted.isEmpty)
    #expect(try stream.deliver(stream.key(kVK_Tab, .keyDown)) == nil)
    let chord = try stream.key(kVK_ANSI_D, .keyDown)
    #expect(stream.deliver(chord) === chord && chord.flags.contains(.maskSecondaryFn))
  }

  @Test func `configured Escape tap is offered once before its replay`() throws {
    let stream = Stream()
    var mapping = ModifierRemapping.Document.legacyEscape
    mapping.isEnabled = true
    _ = stream.escape.session.updateRule(mapping.enabledRule)
    #expect(try stream.deliver(stream.key(kVK_Escape, .keyDown)) == nil)
    let release = try stream.key(kVK_Escape, .keyUp)
    #expect(stream.deliver(release) === release && release.type == .keyUp)
    #expect(stream.observed.map(\.1.keyCode) == [UInt16(kVK_Escape)])
    #expect(stream.emitted.count == 1 && stream.emitted[0].key == kVK_Escape && stream.emitted[0].type == .keyDown)
  }

  @Test func `Tab already held at startup passes repeats and release through`() throws {
    let stream = Stream()
    stream.state.reconcile(held: [UInt16(kVK_Tab)], nativeFn: false)
    let repeated = try stream.key(kVK_Tab, .keyDown)
    repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    let up = try stream.key(kVK_Tab, .keyUp)
    #expect(stream.deliver(repeated) === repeated)
    #expect(stream.deliver(up) === up)
    #expect(!stream.state.active && stream.emitted.isEmpty)
  }

  #if DEBUG
  @Test(arguments: [nil, kVK_ANSI_A, kVK_Tab])
  func `stale startup keys do not block the first Tab hold or tap`(staleKey: Int?) throws {
    var captured: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation { signature, handler, disruption in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disruption,
        operations: .init(start: { _, _, context in captured = context; return context }, stop: { _, _, _ in }),
      )
    }
    let target = ModifierRemapRuntime.Target(pid: 42, launchDate: .distantPast)
    var emitted: [CGEvent] = []
    var rule = ModifierRemapping.Document.WorkflowHold()
    rule.isEnabled = true
    var tabHeld = false
    let host = ModifierRemapRuntime.Host(
      hasAccess: { true },
      secureInput: { false },
      keyHeld: { (tabHeld && $0 == kVK_Tab) || Int($0) == staleKey },
      frontmost: { target },
      notifications: .init(),
      postSystem: { event, _ in emitted.append(event) },
    )
    let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    runtime.applyWorkflowHold(rule)
    defer { runtime.applyWorkflowHold(nil) }
    let context = try #require(captured)
    let fixture = Stream()
    func deliver(_ event: CGEvent) -> CGEvent? {
      if event.getIntegerValueField(.keyboardEventKeycode) == kVK_Tab { tabHeld = event.type == .keyDown }
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target.pid))
      return context.deliver(type: event.type, event: event)
    }
    #expect(try deliver(fixture.key(kVK_Tab, .keyDown)) == nil)
    for type in [CGEventType.keyDown, .keyUp] {
      let edge = try fixture.key(kVK_LeftArrow, type)
      #expect(deliver(edge) === edge)
      #expect(edge.getIntegerValueField(.keyboardEventKeycode) == kVK_Home)
      #expect(edge.flags.contains(.maskSecondaryFn))
    }
    let up = try fixture.key(kVK_Tab, .keyUp)
    #expect(deliver(up) === up && up.type == .flagsChanged && !up.flags.contains(.maskSecondaryFn))
    #expect(emitted.count == 1 && emitted[0].type == .flagsChanged)
    #expect(try deliver(fixture.key(kVK_Tab, .keyDown)) == nil)
    let tapUp = try fixture.key(kVK_Tab, .keyUp)
    #expect(deliver(tapUp) === tapUp && tapUp.type == .keyUp)
    #expect(emitted.last?.type == .keyDown && emitted.last?
      .getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab))
  }
  #endif
}
