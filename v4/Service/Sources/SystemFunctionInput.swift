import AppKit
import Carbon
import IOKit.hidsystem
import MachPortSystem
import ModifierRemappingFeature

/// One physical Tab press. The tap retains the physical identity separately
/// from the keycode/type that it returns to WindowServer.
struct SystemFunctionInput {
  typealias Rule = ModifierRemapping.Document.WorkflowHold
  typealias Emit = (UInt16, CGEventType, CGEventFlags, CGEventTapProxy?) throws -> Void
  private static let fn = UInt16(kVK_Function)
  var rule: Rule?
  private var held: Set<UInt16> = []
  private var sampledHeld: Set<UInt16> = []
  private var pairs: [UInt16: Pair] = [:]
  private var sourceOwned = false
  private(set) var active = false
  private var committed = false
  private var nativeFn = false
  private var flags = CGEventFlags()
  private var tapLimit: UInt64 = 0
  private var tapAllowed = false
  private var tapFlags = CGEventFlags.maskNonCoalesced
  private(set) var forwardingContinuation = false
  private(set) var deadline: UInt64?
  private var fresh: UInt16?
  var ownsFreshPair: Bool { fresh != nil }
  var awaitsRelease: Bool { sourceOwned || !pairs.isEmpty }
  var hasForwardedPairs: Bool { pairs.values.contains { !$0.consumed } }
  var canFollowFocus: Bool { active && committed && !tapAllowed && !hasForwardedPairs }
  func drainsConsumedPair(_ input: MachPortSystem.InterceptedEvent) -> Bool {
    guard let key = Key(input), key.type == .keyUp || key.repeats else { return false }

    return pairs[key.identity]?.consumed == true
  }

  static func recognizesAuxiliary(_ input: MachPortSystem.InterceptedEvent) -> Bool { Key(input) != nil }

  private struct Pair {
    let output: UInt16
    let downFlags: CGEventFlags
    var numericPad: Bool { downFlags.contains(.maskNumericPad) }
    var consumed = false
    var replacement: (key: UInt16, flags: CGEventFlags)?
    var deliveredKey: UInt16 { replacement?.key ?? output }
  }

  mutating func beginEvent() {
    forwardingContinuation = false
    fresh = nil
  }

  mutating func reconcile(held: Set<UInt16>, nativeFn: Bool) {
    self.held.formIntersection(held)
    // Previously observed holds still count for taps, but an ordinary key may have released during the gap.
    sampledHeld = held.filter { $0 != kVK_Tab && pairs[$0] == nil }
    self.nativeFn = nativeFn
    sourceOwned = sourceOwned && held.contains(UInt16(kVK_Tab))
    // HID can retain Tab after a suppressed release. Only a fresh, non-repeat down can start a hold.
    if !sourceOwned { self.held.remove(UInt16(kVK_Tab)) }
    pairs = pairs.filter { held.contains($0.key) }
  }

  mutating func cancel(emit: Emit) throws {
    active = false
    deadline = nil
    if committed, !nativeFn { try emit(Self.fn, .flagsChanged, flags.subtracting(.maskSecondaryFn), nil) }
    committed = false
  }

  /// A stopped tap cannot translate the eventual hardware up. Balance only
  /// the outputs whose identity differs; native pairs still have their own up.
  mutating func releasePairs(
    includeUntranslated: Bool = false, matching input: MachPortSystem.InterceptedEvent? = nil, emit: Emit,
  ) throws {
    let identity: UInt16?
    if let input {
      guard let key = Key(input) else { return }

      identity = key.identity
    } else {
      identity = nil
    }
    for (physical, pair) in pairs where !pair.consumed && (identity == nil || identity == physical) {
      guard includeUntranslated || physical != pair.deliveredKey else { continue }

      var releaseFlags = flags
      if !nativeFn { releaseFlags.remove(.maskSecondaryFn) }
      if pair.numericPad { releaseFlags.insert(.maskNumericPad) }
      try emit(pair.deliveredKey, .keyUp, pair.replacement?.flags ?? releaseFlags, nil)
      pairs[physical]?.consumed = true
    }
  }

  mutating func advance(at time: UInt64, emit: Emit) throws {
    guard let deadline, time >= deadline else { return }

    try commit(proxy: nil, emit: emit)
  }

  private mutating func commit(proxy: CGEventTapProxy?, emit: Emit) throws {
    guard active, !committed else { return }

    if !nativeFn { try emit(Self.fn, .flagsChanged, flags.union(.maskSecondaryFn), proxy) }
    committed = true
    deadline = nil
  }

  /// nil leaves this edge to the other remappers. true forwards this very
  /// event through matching; false consumes an owned physical edge.
  mutating func route(_ input: MachPortSystem.InterceptedEvent, eligible: Bool, emit: Emit) throws -> Bool? {
    beginEvent()
    let event = input.event
    let rawFlags = event.flags
    if input.type == .flagsChanged {
      flags = rawFlags
      if input.keyCode == Self.fn {
        nativeFn = rawFlags.contains(.maskSecondaryFn)
        if active, committed { return false }
      }
      guard active, eligible else { return nil }

      try commit(proxy: input.proxy, emit: emit)
      event.flags.insert(.maskSecondaryFn)
      return true
    }
    guard let key = Key(input) else { return nil }

    flags = rawFlags
    var newDown = false
    if key.type == .keyDown, !key.repeats {
      let wasSampled = sampledHeld.remove(key.identity) != nil
      newDown = held.insert(key.identity).inserted || wasSampled
    }
    if key.type == .keyUp {
      held.remove(key.identity)
      sampledHeld.remove(key.identity)
    }

    if key.identity == kVK_Tab {
      if sourceOwned { return releaseTab(key, event: event, eligible: eligible) }
      guard newDown, eligible else { return nil }

      return beginTab(event, rawFlags: rawFlags)
    }
    return try routeKey(key, input: input, newDown: newDown, eligible: eligible, emit: emit)
  }

  private mutating func releaseTab(_ key: Key, event: CGEvent, eligible: Bool) -> Bool {
    guard key.type == .keyUp else { return false }

    let wasActive = active
    active = false
    sourceOwned = false
    deadline = nil
    if committed {
      committed = false
      guard !nativeFn else { return false }

      event.type = .flagsChanged
      event.setIntegerValueField(.keyboardEventKeycode, value: Int64(Self.fn))
      event.flags.remove(.maskSecondaryFn)
      return true
    }
    if wasActive, eligible, tapAllowed, let rule, event.timestamp <= tapLimit, !isHeld(rule.tapKeyCode) {
      event.type = .keyDown
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.setIntegerValueField(.keyboardEventKeycode, value: Int64(rule.tapKeyCode))
      event.flags = tapFlags
      return true
    }
    return false
  }

  private mutating func beginTab(_ event: CGEvent, rawFlags: CGEventFlags) -> Bool? {
    guard let rule else { return nil }

    tapFlags = .maskNonCoalesced
    if !rule.sourceFlags.contains(rawFlags.rawValue) {
      // The stock preset stores individual sides, not combinations. Respect custom restrictions.
      guard rule.tapKeyCode == kVK_Tab, Set(rule.sourceFlags) == Set(ModifierRemapping.Document.legacyTabFlags),
            rawFlags.rawValue != 0 else { return nil }

      let combined = rule.sourceFlags.filter { rawFlags.rawValue & $0 == $0 }.reduce(0, |)
      guard combined == rawFlags.rawValue else { return nil }

      tapFlags = rawFlags
    }

    sourceOwned = true
    active = true
    // Unrelated samples cannot establish a chord. Observed holds still block custom taps.
    tapAllowed = rule.tapKeyCode == kVK_Tab || held.count == 1
    tapLimit = event.timestamp + UInt64(rule.tapMilliseconds) * 1_000_000
    deadline = event.timestamp + UInt64(max(0, rule.tapMilliseconds - 10)) * 1_000_000
    return false
  }

  private mutating func routeKey(
    _ key: Key, input: MachPortSystem.InterceptedEvent, newDown: Bool, eligible: Bool, emit: Emit,
  ) throws -> Bool? {
    let event = input.event
    let rawFlags = event.flags
    tapAllowed = false
    if let pair = pairs[key.identity] {
      if key.type == .keyUp { pairs.removeValue(forKey: key.identity) }
      guard !pair.consumed else { return false }

      forwardingContinuation = true
      key.apply(pair, to: event, includeFn: active && committed)
      if key.type == .keyDown { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
      return true
    }
    guard newDown else { return nil }

    if pairs.values.contains(where: { !$0.consumed && $0.deliveredKey == key.identity }) {
      pairs[key.identity] = Pair(output: key.identity, downFlags: rawFlags, consumed: true)
      return false
    }
    guard active, eligible, let rule else { return nil }

    if key.type != input.type, rule.functionTranslations[String(key.virtual)] == nil { return nil }
    try commit(proxy: input.proxy, emit: emit)
    let logical = rule.decorated(keyCode: key.virtual, flags: rawFlags)
    // An already forwarded output must keep its own release. Consume the
    // colliding physical pair instead of delivering a second down/early up.
    let occupied = pairs.values.contains { !$0.consumed && $0.deliveredKey == logical.keyCode }
      || (logical.keyCode != key.identity && isHeld(logical.keyCode) && pairs[logical.keyCode] == nil)
    let pair = Pair(output: logical.keyCode, downFlags: logical.flags, consumed: occupied)
    pairs[key.identity] = pair
    guard !occupied else { return false }

    fresh = key.identity
    key.apply(pair, to: event, includeFn: true)
    return true
  }

  mutating func finishMatch(
    _ input: MachPortSystem.InterceptedEvent,
    forwards: Bool,
    emit: Emit,
  ) throws -> Bool {
    try ModifierRemapRuntime.finishTap(input, forwards: forwards, emit: emit)
    guard let fresh else { return forwards }

    defer { self.fresh = nil }
    var pass = forwards
    let code = UInt16(exactly: input.logicalKeyCode)
    if pass, let key = code, let pair = pairs[fresh], key != pair.output || input.event.flags != pair.downFlags {
      // Normal repeats/up still enter the next stage with the intermediate
      // code. If the stream breaks, release the output that actually left it.
      pairs[fresh]?.replacement = (key, input.event.flags)
      pass = !pairs.contains { $0.key != fresh && !$0.value.consumed && $0.value.deliveredKey == key }
        && (key == fresh || !isHeld(key) || pairs[key] != nil)
    }
    pairs[fresh]?.consumed = !pass
    return pass
  }

  private func isHeld(_ key: UInt16) -> Bool {
    held.contains(key) || sampledHeld.contains(key)
  }

  private struct Key {
    let identity: UInt16
    let virtual: UInt16
    let type: CGEventType
    let repeats: Bool

    init?(_ input: MachPortSystem.InterceptedEvent) {
      if input.type == .keyDown || input.type == .keyUp, let code = UInt16(exactly: input.keyCode), code < 0x8000 {
        identity = code
        virtual = code
        type = input.type
        repeats = input.isRepeat
      } else {
        guard input.type.rawValue == NSEvent.EventType.systemDefined.rawValue,
              let ns = NSEvent(cgEvent: input.event), ns.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS,
              let aux = UInt16(exactly: ns.data1 >> 16), let code = Self.auxiliary[Int32(aux)] else { return nil }

        let state = (ns.data1 >> 8) & 0xFF
        guard state == NX_KEYDOWN || state == NX_KEYUP else { return nil }

        identity = 0x8000 | aux
        virtual = code
        type = state == NX_KEYDOWN ? .keyDown : .keyUp
        repeats = ns.data1 & 1 != 0
      }
    }

    func apply(_ pair: Pair, to event: CGEvent, includeFn: Bool) {
      event.type = type
      event.setIntegerValueField(.keyboardEventKeycode, value: Int64(pair.output))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
      if includeFn { event.flags.insert(.maskSecondaryFn) }
      if pair.numericPad { event.flags.insert(.maskNumericPad) }
    }

    /// NX auxiliary IDs are not virtual keycodes. Only bridge controls whose
    /// meaning is known; e.g. Eject is not virtual key 71.
    static let auxiliary: [Int32: UInt16] = [
      NX_KEYTYPE_SOUND_UP: 110, NX_KEYTYPE_SOUND_DOWN: 111, NX_KEYTYPE_MUTE: 113,
      NX_KEYTYPE_BRIGHTNESS_UP: 144, NX_KEYTYPE_BRIGHTNESS_DOWN: 145,
      NX_KEYTYPE_PLAY: 176, NX_KEYTYPE_NEXT: 115, NX_KEYTYPE_PREVIOUS: 114,
      NX_KEYTYPE_ILLUMINATION_UP: 150, NX_KEYTYPE_ILLUMINATION_DOWN: 153,
    ]
  }
}
