import AppKit
import Carbon
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

#if DEBUG
@MainActor
struct SystemFunctionReconciliationTests {
  private static let sampledKeys: Set<UInt16> = [38, 40, 123, 124, 126]

  @Test(arguments: [false, true])
  func `sampled keys still start a chord on their first physical down`(recovering: Bool) throws {
    let stream = try Stream(sampled: recovering ? [] : Self.sampledKeys)
    defer { stream.runtime.stop() }
    if recovering { try stream.recover(with: Self.sampledKeys) }

    let tab = try stream.send(kVK_Tab, .keyDown)
    #expect(tab == nil)
    let repeatBeforeDown = try stream.send(kVK_LeftArrow, .keyDown, repeating: true)
    #expect(repeatBeforeDown == .init(kVK_LeftArrow, .keyDown, repeating: true))
    #expect(stream.emitted.isEmpty)
    for (physical, logical) in [(kVK_LeftArrow, kVK_Home), (kVK_RightArrow, kVK_End), (kVK_UpArrow, kVK_PageUp),
                                (kVK_ANSI_J, kVK_ANSI_J), (kVK_ANSI_K, kVK_ANSI_K)] {
      let down = try stream.send(physical, .keyDown)
      let repeated = try stream.send(physical, .keyDown, repeating: true)
      let up = try stream.send(physical, .keyUp)
      #expect(down == .init(logical, .keyDown, fn: true))
      #expect(repeated == .init(logical, .keyDown, fn: true, repeating: true))
      #expect(up == .init(logical, .keyUp, fn: true))
    }
    let end = try stream.send(kVK_Tab, .keyUp)
    #expect(end == .init(kVK_Function, .flagsChanged))
    #expect(stream.emitted == [.init(kVK_Function, .flagsChanged, fn: true)])
  }

  @Test func `a fresh chord works after repeated gaps that miss an observed release`() throws {
    let stream = try Stream(sampled: [])
    defer { stream.runtime.stop() }
    for _ in 0 ..< 2 {
      let plain = try stream.send(kVK_ANSI_J, .keyDown)
      #expect(plain == .init(kVK_ANSI_J, .keyDown))
      try stream.recover(with: [UInt16(kVK_ANSI_J)])

      #expect(try stream.send(kVK_Tab, .keyDown) == nil)
      #expect(try stream.send(kVK_ANSI_J, .keyDown, repeating: true) == .init(kVK_ANSI_J, .keyDown, repeating: true))
      #expect(try stream.send(kVK_ANSI_J, .keyDown) == .init(kVK_ANSI_J, .keyDown, fn: true))
      #expect(try stream.send(kVK_ANSI_J, .keyUp) == .init(kVK_ANSI_J, .keyUp, fn: true))
      #expect(try stream.send(kVK_Tab, .keyUp) == .init(kVK_Function, .flagsChanged))
    }
    #expect(stream.emitted == Array(repeating: .init(kVK_Function, .flagsChanged, fn: true), count: 2))
  }

  @Test(arguments: [false, true], [false, true])
  func `a sampled or observed destination remains occupied until its release`(observed: Bool, recovering: Bool) throws {
    let stream = try Stream(sampled: observed ? [] : [UInt16(kVK_UpArrow)])
    defer { stream.runtime.stop() }
    if observed {
      let down = try stream.send(kVK_UpArrow, .keyDown)
      #expect(down == .init(kVK_UpArrow, .keyDown))
    }
    if recovering { try stream.recover(with: [UInt16(kVK_UpArrow)]) }

    let tab = try stream.send(kVK_Tab, .keyDown)
    let unpairedRepeat = try stream.send(kVK_Escape, .keyDown, repeating: true)
    let collision = try stream.send(kVK_Escape, .keyDown)
    #expect(tab == nil)
    #expect(unpairedRepeat == .init(kVK_Escape, .keyDown, repeating: true))
    #expect(collision == nil)
    let destinationUp = try stream.send(kVK_UpArrow, .keyUp)
    let stillSuppressed = try stream.send(kVK_Escape, .keyDown, repeating: true)
    let suppressedUp = try stream.send(kVK_Escape, .keyUp)
    #expect(destinationUp == .init(kVK_UpArrow, .keyUp))
    #expect(stillSuppressed == nil)
    #expect(suppressedUp == nil)
    let down = try stream.send(kVK_Escape, .keyDown)
    let up = try stream.send(kVK_Escape, .keyUp)
    let end = try stream.send(kVK_Tab, .keyUp)
    #expect(down == .init(kVK_UpArrow, .keyDown, fn: true))
    #expect(up == .init(kVK_UpArrow, .keyUp, fn: true))
    #expect(end == .init(kVK_Function, .flagsChanged))
    #expect(stream.emitted == [.init(kVK_Function, .flagsChanged, fn: true)])
  }

  @Test func `a drained pair stays owned across recovery until its release`() throws {
    let stream = try Stream(sampled: [])
    defer { stream.runtime.stop() }
    #expect(try stream.send(kVK_Tab, .keyDown) == nil)
    #expect(try stream.send(kVK_LeftArrow, .keyDown) == .init(kVK_Home, .keyDown, fn: true))
    try stream.recover(with: [UInt16(kVK_LeftArrow)])

    #expect(try stream.send(kVK_Tab, .keyDown) == nil)
    #expect(try stream.send(kVK_LeftArrow, .keyDown) == nil)
    #expect(try stream.send(kVK_LeftArrow, .keyDown, repeating: true) == nil)
    #expect(try stream.send(kVK_LeftArrow, .keyUp) == nil)
    #expect(try stream.send(kVK_LeftArrow, .keyDown) == .init(kVK_Home, .keyDown, fn: true))
    #expect(try stream.send(kVK_LeftArrow, .keyUp) == .init(kVK_Home, .keyUp, fn: true))
    #expect(try stream.send(kVK_Tab, .keyUp) == .init(kVK_Function, .flagsChanged))
  }

  @Test(arguments: [false, true], [false, true])
  func `a custom tap ignores unrelated samples but preserves held keys`(occupied: Bool, observed: Bool) throws {
    let tap = kVK_ANSI_J
    let key = occupied ? tap : kVK_ANSI_K
    let stream = try Stream(sampled: observed ? [] : [UInt16(key)], tap: tap)
    defer { stream.runtime.stop() }
    if observed {
      let existing = try stream.send(key, .keyDown)
      #expect(existing == .init(key, .keyDown))
    }
    let down = try stream.send(kVK_Tab, .keyDown)
    let up = try stream.send(kVK_Tab, .keyUp)
    let suppressTap = occupied || observed
    #expect(down == nil)
    #expect(up == (suppressTap ? nil : .init(tap, .keyUp)))
    #expect(stream.emitted == (suppressTap ? [] : [.init(tap, .keyDown)]))
  }

  @Test(arguments: [false, true])
  func `a custom tap after recovery respects a previously observed hold`(observed: Bool) throws {
    let stream = try Stream(sampled: [], tap: kVK_ANSI_J)
    defer { stream.runtime.stop() }
    if observed {
      #expect(try stream.send(kVK_ANSI_K, .keyDown) == .init(kVK_ANSI_K, .keyDown))
    }
    try stream.recover(with: [UInt16(kVK_ANSI_K)])

    #expect(try stream.send(kVK_Tab, .keyDown) == nil)
    #expect(try stream.send(kVK_Tab, .keyUp) == (observed ? nil : .init(kVK_ANSI_J, .keyUp)))
    #expect(stream.emitted == (observed ? [] : [.init(kVK_ANSI_J, .keyDown)]))

    #expect(try stream.send(kVK_ANSI_K, .keyUp) == .init(kVK_ANSI_K, .keyUp))
    #expect(try stream.send(kVK_Tab, .keyDown) == nil)
    #expect(try stream.send(kVK_Tab, .keyUp) == .init(kVK_ANSI_J, .keyUp))
    #expect(stream.emitted.last == .init(kVK_ANSI_J, .keyDown))
  }

  private struct Edge: Equatable {
    let code: Int
    let type: CGEventType
    let fn: Bool
    let repeating: Bool

    init(_ code: Int, _ type: CGEventType, fn: Bool = false, repeating: Bool = false) {
      self.code = code
      self.type = type
      self.fn = fn
      self.repeating = repeating
    }

    init(_ event: CGEvent) {
      code = Int(event.getIntegerValueField(.keyboardEventKeycode))
      type = event.type
      fn = event.flags.contains(.maskSecondaryFn)
      repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    }
  }

  @MainActor private final class Stream {
    private var context: MachPortSystem.EventTap.Context?
    private let target = ModifierRemapRuntime.Target(pid: 42, launchDate: .distantPast)
    private var sampled: Set<UInt16>
    private var tabHeld = false
    private var secure = false
    private var rule = ModifierRemapping.Document.WorkflowHold()
    private(set) var emitted: [Edge] = []

    lazy var runtime: ModifierRemapRuntime = {
      let keyboard = KeyboardActivation { [weak self] signature, handler, disruption in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disruption,
          operations: .init(
            start: { _, _, context in self?.context = context; return context },
            stop: { _, _, _ in },
          ),
        )
      }
      return .init(
        keyboard: keyboard,
        host: .init(
          hasAccess: { true },
          secureInput: { [unowned self] in secure },
          sessionActive: { true },
          keyHeld: { [unowned self] code in (code == kVK_Tab && tabHeld) || sampled.contains(code) },
          physicalFlags: { [] },
          canPost: { true },
          frontmost: { [unowned self] in target },
          notifications: .init(),
          postSystem: { [unowned self] event, _ in emitted.append(Edge(event)) },
        ),
        isV3Running: { false },
      )
    }()

    init(sampled: Set<UInt16>, tap: Int = kVK_Tab) throws {
      self.sampled = sampled
      rule.isEnabled = true
      rule.tapKeyCode = UInt16(tap)
      runtime.applyWorkflowHold(rule)
      try #require(runtime.isWorkflowHoldActive)
    }

    func recover(with sampled: Set<UInt16>) throws {
      if !tabHeld {
        let down = try send(kVK_Tab, .keyDown)
        try #require(down == nil)
      }
      secure = true
      runtime.suspendForSecureInput()
      self.sampled = sampled
      secure = false
      runtime.applyWorkflowHold(rule)
      let up = try send(kVK_Tab, .keyUp)
      try #require(up == nil)
    }

    func send(_ code: Int, _ type: CGEventType, repeating: Bool = false) throws -> Edge? {
      if code == kVK_Tab { tabHeld = type == .keyDown }
      let context = try #require(context)
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
      event.flags = .maskNonCoalesced
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target.pid))
      return context.deliver(type: type, event: event).map(Edge.init)
    }
  }
}
#endif
