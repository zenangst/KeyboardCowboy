import AppKit
import HostInput
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
struct PlaybackEdgeLifecycleTests {
  @Test(arguments: [HostInput.KeystrokeDelivery.systemWide, .originalApp])
  func `focus loss releases once to the original application`(delivery: HostInput.KeystrokeDelivery) throws {
    let fixture = Fixture(delivery: delivery)
    let up = try fixture.press()
    fixture.hasFocus = false

    #expect(!fixture.keyboard.handle(up, remap: { _ in true }))
    fixture.keyboard.stopAfterDisruption()

    #expect(fixture.posted.map(\.type) == [.keyDown, .keyUp])
    #expect(fixture.posted.map(\.delivery) == [delivery, .originalApp])
    #expect(fixture.posted.allSatisfy { $0.target === fixture.target })
    #expect(fixture.keyboard.playbackEdges.isEmpty)
  }

  enum Interruption: CaseIterable {
    case authorized, secureInput, postingDenied, staleLaunch, terminated
  }

  @Test(arguments: Interruption.allCases)
  func `interruption releases only when the target and posting are still valid`(interruption: Interruption) throws {
    let fixture = Fixture()
    _ = try fixture.press()
    switch interruption {
    case .authorized: break
    case .secureInput: fixture.secure = true
    case .postingDenied: fixture.canPost = false
    case .staleLaunch: fixture.target.date = Date(timeIntervalSince1970: 2)
    case .terminated: fixture.target.hasExited = true
    }

    fixture.keyboard.stopAfterDisruption()
    fixture.keyboard.stopTap()

    #expect(fixture.posted.map(\.type) == (interruption == .authorized ? [.keyDown, .keyUp] : [.keyDown]))
    #expect(fixture.keyboard.playbackEdges.isEmpty)
  }

  @Test func `secure input detected on the owned physical release cannot post an up`() throws {
    let fixture = Fixture()
    let up = try fixture.press()
    fixture.secure = true

    #expect(!fixture.keyboard.handle(up, remap: { _ in true }))
    fixture.secure = false
    fixture.keyboard.stopAfterDisruption()

    #expect(fixture.posted.map(\.type) == [.keyDown])
    #expect(fixture.keyboard.playbackEdges.isEmpty)
  }

  @Test(arguments: [1, 2])
  func `repeat reuses held outputs and releases them once`(count: Int) throws {
    let fixture = Fixture()
    let up = try fixture.press(outputCount: count)
    let repeatDown = try fixture.event(.keyDown, isRepeat: true)
    #expect(fixture.receive(repeatDown))
    repeatDown.event.flags = .maskShift
    #expect(fixture.receive(repeatDown))
    #expect(fixture.receive(up))
    #expect(!fixture.receive(up))

    let keyCodes = Array(1 ... count).map(Int64.init)
    #expect(fixture.posted.map(\.code) == keyCodes + keyCodes + keyCodes)
    #expect(fixture.posted.map(\.type) == Array(repeating: .keyDown, count: count * 2) +
      Array(repeating: .keyUp, count: count))
    #expect(fixture.posted.map(\.isRepeat) == Array(repeating: false, count: count) +
      Array(repeating: count == 1, count: count) + Array(repeating: false, count: count))
    #expect(fixture.keyboard.playbackEdges.isEmpty)
  }

  @Test func `tap stop inside repeat remap releases once and aborts further downs`() throws {
    let fixture = Fixture()
    let up = try fixture.press()
    let repeatDown = try fixture.event(.keyDown, isRepeat: true)
    #expect(fixture.receive(repeatDown, remap: { _ in
      fixture.keyboard.stopTap()
      return true
    }))
    #expect(!fixture.receive(up))

    #expect(fixture.posted.map(\.type) == [.keyDown, .keyUp])
    #expect(fixture.keyboard.playbackEdges.isEmpty)
  }

  private final class Target: NSRunningApplication, @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1)
    var hasExited = false
    override var launchDate: Date? { date }
    override var isTerminated: Bool { hasExited }
    override var hash: Int { ObjectIdentifier(self).hashValue }
    override func isEqual(_ object: Any?) -> Bool { (object as? Target) === self }
  }

  @MainActor
  private final class Fixture {
    struct Posted {
      let type: CGEventType
      let target: NSRunningApplication
      let delivery: HostInput.KeystrokeDelivery
      let code: Int64
      let isRepeat: Bool
    }

    let target = Target()
    let other = Target()
    let delivery: HostInput.KeystrokeDelivery
    var hasFocus = true
    var canPost = true
    var secure = false
    var posted: [Posted] = []
    lazy var keyboard = KeyboardActivation(
      frontmost: { [unowned self] in hasFocus ? target : other },
      canPost: { [unowned self] in canPost },
      hasAccess: { true },
      secureInput: { [unowned self] in secure },
      postReplay: { _, _ in Issue.record("Unexpected leader replay") },
      postPlaybackEvent: { [unowned self] event, target, delivery in
        posted.append(.init(
          type: event.type, target: target, delivery: delivery,
          code: event.getIntegerValueField(.keyboardEventKeycode),
          isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
        ))
      },
    )

    init(delivery: HostInput.KeystrokeDelivery = .systemWide) {
      self.delivery = delivery
    }

    func event(_ type: CGEventType, isRepeat: Bool = false) throws -> MachPortSystem.InterceptedEvent {
      let code: UInt16 = 4
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
      event.flags = []
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventKeyboardType, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
      return MachPortSystem.InterceptedEvent(
        id: UUID(), event: event, eventSource: nil, type: type, keyCode: Int64(code), isRepeat: isRepeat, proxy: nil,
      )
    }

    func receive(
      _ event: MachPortSystem.InterceptedEvent, remap: KeyboardActivation.RemapEvent = { _ in true },
    ) -> Bool {
      keyboard.receivePlaybackEdges(
        event, remap: remap, physicalFlags: event.event.flags, layoutIsCurrent: { _ in true },
      )
    }

    func press(outputCount: Int = 1) throws -> MachPortSystem.InterceptedEvent {
      let event = try event(.keyUp)
      let key = try #require(KeyboardActivation.PeekKey(event))
      let outputs: [KeyboardActivation.PlaybackEdges.Output] = (1 ... outputCount).map { (UInt16($0), .maskCommand) }
      let edges = try KeyboardActivation.PlaybackEdges.prepare(
        outputs,
        poster: MachPortSystem.KeyboardEventPoster(
          eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
        ),
      )
      keyboard.playbackEdges[key] = .init(
        target: target, launchDate: target.date, flags: 0, delivery: delivery, outputs: outputs, ups: edges.ups,
      )
      for down in edges.downs { keyboard.postPlaybackEvent(down, target, delivery) }
      return event
    }
  }
}
