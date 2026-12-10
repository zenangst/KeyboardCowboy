import Carbon
import CoreGraphics
import Foundation
import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
private final class LayerFixture {
  typealias Remap = ModifierRemapping
  struct Posted: Equatable {
    let edge: Remap.Event
    let flags: CGEventFlags
    let target: MomentaryLayerInput.Target
  }

  static let quote = MomentaryLayerInput.quote
  static let letter = UInt16(kVK_ANSI_J)
  static let digit = UInt16(kVK_ANSI_Keypad1)
  static let otherLetter = UInt16(kVK_ANSI_K)
  static let otherDigit = UInt16(kVK_ANSI_Keypad2)
  static let first = MomentaryLayerInput.Target(pid: 1, launchDate: .distantPast)
  static let second = MomentaryLayerInput.Target(pid: 1, launchDate: .distantFuture)
  var frontmost: MomentaryLayerInput.Target? = first
  var layer = MomentaryLayerInput()
  var escape = ModifierRemapInput()
  var escapeDelivery = Remap.OutputDelivery()
  var posted: [Posted] = []
  var postedEscape: [Remap.Event] = []
  var matched: [Int64] = []
  var failPosting: Remap.Event.Phase?
  var failLayerEdge: Remap.Event?
  var failEscape: Remap.Event?
  var failed = false
  private let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )

  init(held: Set<UInt16> = [], withEscape: Bool = false) throws {
    let configured = try #require(Remap.MomentaryLayer(sourceKeyCode: Self.quote, holdDuration: .milliseconds(200),
                                                       bindings: [
                                                         .init(sourceKeyCode: Self.letter, targetKeyCode: Self.digit),
                                                         .init(sourceKeyCode: Self.otherLetter, targetKeyCode: Self.otherDigit),
                                                       ]))
    #expect(MomentaryLayerInput.supports(configured))
    let applied = layer.replace(with: configured, flags: [], post: post)
    #expect(applied)
    layer.reset(held: held)
    if withEscape {
      _ = escape.session.updateRule(.init(source: .escape, tapKeyCode: ModifierRemapInput.source,
                                          holdModifier: .leftControl, holdDuration: .milliseconds(200)))
    }
  }

  func post(_ edge: Remap.Event, _ flags: CGEventFlags, _ target: MomentaryLayerInput.Target) throws {
    struct Rejected: Error {}
    if edge.phase == failPosting || edge == failLayerEdge { throw Rejected() }

    let event = try poster.createEvent(keyCode: edge.keyCode, action: edge.phase == .up ? .up : .down,
                                       flags: flags, isRepeat: edge.phase == .repeated)
    #expect(event.getIntegerValueField(.eventSourceUserData) == KeyboardActivation.syntheticSignature)
    #expect(event.getIntegerValueField(.keyboardEventAutorepeat) == (edge.phase == .repeated ? 1 : 0))
    #expect(event.flags == flags)
    // A posted replacement bypasses the same router; no post reaches the OS.
    _ = router.route(event, type: event.type) { _ in
      Issue.record("Tagged replacement re-entered the keyboard tap")
      return .passThrough
    }
    posted.append(.init(edge: edge, flags: flags, target: target))
  }

  func send(_ key: UInt16, _ phase: Remap.Event.Phase, _ milliseconds: Int,
            flags: CGEventFlags = [], timestamp: UInt64? = nil) throws -> Bool
  {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: phase != .up))
    event.flags = flags
    if let timestamp { event.timestamp = timestamp }
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: phase == .repeated ? 1 : 0)
    return router.route(event, type: event.type) { raw in
      let forwards = KeyboardActivation.route(raw) { physical in
        let result = ModifierRemapRuntime.route(
          physical, at: .milliseconds(milliseconds), escape: &escape, escapeDelivery: &escapeDelivery,
          drainingEscape: false, layer: &layer, frontmost: { self.frontmost },
          postEscape: { edge, _ in
            struct Rejected: Error {}
            if edge == self.failEscape { throw Rejected() }
            self.postedEscape.append(edge)
          }, postLayer: post,
        )
        failed = failed || result.failed || result.escapeFailed
        return result.forwards
      } match: { matched.append($0.keyCode) }
      return forwards ? .passThrough : .suppress
    } != nil
  }
}

@MainActor
@Test(arguments: [false, true])
func `failed Escape posting still consumes the hardware release`(hold: Bool) throws {
  let fixture = try LayerFixture(withEscape: true)
  let escape = ModifierRemapInput.source
  #expect(try !fixture.send(escape, .down, 0))
  if hold { #expect(try fixture.send(UInt16(kVK_ANSI_A), .down, 20)) }
  fixture.failEscape = hold
    ? .init(keyCode: ModifierRemapInput.control.keyCode, phase: .up)
    : .init(keyCode: escape, phase: .down)
  #expect(try !fixture.send(escape, .up, 40))
  #expect(fixture.failed)
}

@MainActor
@Test func `Escape failure on a layer-owned release consumes the physical letter up`() throws {
  let fixture = try LayerFixture(withEscape: true)
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(LayerFixture.letter, .down, 10))
  #expect(try !fixture.send(LayerFixture.quote, .up, 20))
  #expect(try !fixture.send(ModifierRemapInput.source, .down, 30))
  fixture.failEscape = .init(keyCode: ModifierRemapInput.control.keyCode, phase: .down)
  #expect(try !fixture.send(LayerFixture.letter, .up, 250))
  #expect(fixture.failed)
  #expect(fixture.posted.map(\.edge.phase) == [.down, .up])
  #expect(!fixture.layer.awaitsSuppressedRelease)
}

@MainActor
@Test func `keypad cleanup retries after the physical drain without duplicating accepted ups`() throws {
  let fixture = try LayerFixture()
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(LayerFixture.letter, .down, 10))
  #expect(try !fixture.send(LayerFixture.otherLetter, .down, 20))
  fixture.failLayerEdge = .init(keyCode: LayerFixture.digit, phase: .up)
  fixture.frontmost = LayerFixture.second
  #expect(try !fixture.send(LayerFixture.letter, .up, 30))
  #expect(try !fixture.send(LayerFixture.otherLetter, .up, 40))
  #expect(try !fixture.send(LayerFixture.quote, .up, 50))
  #expect(!fixture.layer.awaitsSuppressedRelease)
  #expect(fixture.layer.hasPendingCleanup)
  fixture.failLayerEdge = nil
  #expect(try fixture.send(LayerFixture.letter, .down, 60))
  #expect(try fixture.send(LayerFixture.letter, .up, 70))
  #expect(!fixture.layer.hasPendingCleanup)
  #expect(fixture.posted.map(\.edge) == [
    .init(keyCode: LayerFixture.digit, phase: .down),
    .init(keyCode: LayerFixture.otherDigit, phase: .down),
    .init(keyCode: LayerFixture.otherDigit, phase: .up),
    .init(keyCode: LayerFixture.digit, phase: .up),
  ])
  #expect(fixture.posted.allSatisfy { $0.target == LayerFixture.first })
}

@MainActor
@Test func `arming Escape on an active layer baselines held Escape and Control`() throws {
  let fixture = try LayerFixture(withEscape: true)
  let escape = ModifierRemapInput.source
  let control = ModifierRemapInput.control.keyCode
  let controlFlags = try #require(ModifierRemapInput.control.replacingPressedState(in: [], with: true))
  fixture.escape.arm(held: [escape, control], flags: controlFlags, at: 0, streamGap: false)
  #expect(try fixture.send(escape, .down, 0, flags: controlFlags))
  #expect(try fixture.send(escape, .up, 10, flags: controlFlags))
  #expect(try !fixture.send(escape, .down, 20, flags: controlFlags))
  #expect(try fixture.send(UInt16(kVK_ANSI_A), .down, 30, flags: controlFlags))
  #expect(try !fixture.send(escape, .up, 40, flags: controlFlags))
  #expect(fixture.postedEscape.isEmpty)
}

@MainActor
@Test func `rearming after a gap drops stale ownership and never interprets queued downs as new remaps`() throws {
  let fixture = try LayerFixture(withEscape: true)
  let escape = ModifierRemapInput.source
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(escape, .down, 10))
  fixture.layer.reset(held: [], armedAt: 100)
  fixture.escape.arm(held: [], flags: [], at: 100)
  #expect(try !fixture.send(LayerFixture.quote, .down, 20, timestamp: 99))
  #expect(try !fixture.send(escape, .down, 30, timestamp: 99))
  #expect(try !fixture.send(LayerFixture.quote, .up, 40, timestamp: 101))
  #expect(try !fixture.send(escape, .up, 50, timestamp: 102))
  #expect(fixture.posted.isEmpty && fixture.postedEscape.isEmpty)
  #expect(try !fixture.send(LayerFixture.quote, .down, 60, timestamp: 103))
  #expect(try !fixture.send(LayerFixture.quote, .up, 70, timestamp: 104))
  #expect(fixture.posted.map(\.edge.phase) == [.down, .up])
}

@MainActor
@Test func `rearming on the same tap retains releases queued beyond the physical snapshot`() throws {
  let fixture = try LayerFixture(withEscape: true)
  let escape = ModifierRemapInput.source
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(escape, .down, 10))
  fixture.layer.reset(held: [], armedAt: 100, streamGap: false)
  fixture.escape.arm(held: [], flags: [], at: 100, streamGap: false)
  #expect(try !fixture.send(LayerFixture.quote, .up, 20, timestamp: 101))
  #expect(try !fixture.send(escape, .up, 30, timestamp: 102))
  #expect(fixture.posted.isEmpty && fixture.postedEscape.isEmpty)
}

@MainActor
@Test func `Quote tap snapshots modifiers and forwards both original edges without an app target`() throws {
  let fixture = try LayerFixture()
  #expect(try !fixture.send(LayerFixture.quote, .down, 0, flags: .maskShift))
  #expect(try !fixture.send(LayerFixture.quote, .up, 20))
  #expect(fixture.posted.map(\.flags) == [.maskShift, .maskShift])
  fixture.posted.removeAll()
  fixture.frontmost = nil
  #expect(try fixture.send(LayerFixture.quote, .down, 30))
  fixture.frontmost = LayerFixture.first
  #expect(try fixture.send(LayerFixture.quote, .up, 40))
  #expect(fixture.posted.isEmpty)
}

@MainActor
@Test func `shared route projects Escape Control and latches keypad through Quote release`() throws {
  let fixture = try LayerFixture(withEscape: true)
  #expect(try !fixture.send(ModifierRemapInput.source, .down, 0))
  #expect(try !fixture.send(LayerFixture.quote, .down, 20))
  #expect(try !fixture.send(LayerFixture.letter, .down, 30))
  #expect(try !fixture.send(LayerFixture.quote, .up, 40))
  #expect(try !fixture.send(LayerFixture.letter, .repeated, 50))
  #expect(try !fixture.send(LayerFixture.letter, .up, 60))
  #expect(try !fixture.send(ModifierRemapInput.source, .up, 70))
  #expect(fixture.posted.map(\.edge) == [.down, .repeated, .up].map {
    .init(keyCode: LayerFixture.digit, phase: $0)
  })
  #expect(fixture.posted.allSatisfy { $0.flags.contains([.maskControl, .maskNumericPad]) })
  #expect(fixture.postedEscape.map(\.phase) == [.down, .up])
  #expect(fixture.matched.isEmpty)
  #expect(try fixture.send(LayerFixture.letter, .down, 80))
  #expect(try fixture.send(LayerFixture.letter, .up, 90))
  #expect(fixture.matched == [Int64(LayerFixture.letter)])
}

@MainActor
@Test func `Quote taps stay with the original process and stale pairs drain after a focus change`() throws {
  let fixture = try LayerFixture()
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(LayerFixture.quote, .up, 20))
  #expect(fixture.posted.map(\.edge) == [.down, .up].map { .init(keyCode: LayerFixture.quote, phase: $0) })
  #expect(fixture.posted.allSatisfy { $0.target == LayerFixture.first && !$0.flags.contains(.maskNumericPad) })
  fixture.posted.removeAll()

  #expect(try !fixture.send(LayerFixture.quote, .down, 30))
  fixture.frontmost = LayerFixture.second
  #expect(try !fixture.send(LayerFixture.quote, .up, 40))
  #expect(fixture.posted.isEmpty)

  fixture.frontmost = LayerFixture.first
  #expect(try !fixture.send(LayerFixture.quote, .down, 50))
  #expect(try !fixture.send(LayerFixture.letter, .down, 60))
  fixture.frontmost = LayerFixture.second
  #expect(try !fixture.send(LayerFixture.letter, .repeated, 70))
  #expect(try !fixture.send(LayerFixture.quote, .up, 80))
  #expect(try !fixture.send(LayerFixture.letter, .up, 90))
  #expect(fixture.posted.map(\.edge.phase) == [.down, .up])
  #expect(fixture.posted.allSatisfy { $0.target == LayerFixture.first })
}

@MainActor
@Test func `held keypad baselines and overlapping physical presses never share output`() throws {
  let fixture = try LayerFixture(held: [LayerFixture.digit])
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try fixture.send(LayerFixture.letter, .down, 10))
  #expect(try fixture.send(LayerFixture.digit, .up, 20))
  #expect(try fixture.send(LayerFixture.letter, .up, 30))
  #expect(try !fixture.send(LayerFixture.letter, .down, 40))
  #expect(try !fixture.send(LayerFixture.digit, .down, 50))
  #expect(try !fixture.send(LayerFixture.letter, .up, 60))
  #expect(try !fixture.send(LayerFixture.digit, .repeated, 70))
  #expect(try !fixture.send(LayerFixture.digit, .up, 80))
  #expect(try !fixture.send(LayerFixture.quote, .up, 90))
  #expect(fixture.posted.map(\.edge.phase) == [.down, .up])
}

@MainActor
@Test(arguments: [false, true])
func `disable and failed posting release only owned output and drain physical pairs`(failOnRepeat: Bool) throws {
  let fixture = try LayerFixture()
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(LayerFixture.letter, .down, 20))
  if failOnRepeat {
    fixture.failPosting = .repeated
    #expect(try !fixture.send(LayerFixture.letter, .repeated, 30))
    #expect(fixture.failed)
  } else {
    let cleanedUp = fixture.layer.replace(with: nil, flags: [], post: fixture.post)
    #expect(cleanedUp)
  }
  #expect(fixture.layer.layer == nil)
  #expect(fixture.layer.awaitsSuppressedRelease)
  #expect(try !fixture.send(LayerFixture.letter, .down, 40))
  #expect(try !fixture.send(LayerFixture.quote, .up, 50))
  #expect(try !fixture.send(LayerFixture.letter, .up, 60))
  #expect(!fixture.layer.awaitsSuppressedRelease)
  #expect(fixture.posted.map(\.edge.phase) == [.down, .up])
}

@MainActor
@Test func `rejected keypad down drains the source without posting an unowned up`() throws {
  let fixture = try LayerFixture()
  fixture.failPosting = .down
  #expect(try !fixture.send(LayerFixture.quote, .down, 0))
  #expect(try !fixture.send(LayerFixture.letter, .down, 20))
  #expect(fixture.failed)
  #expect(fixture.layer.layer == nil)
  #expect(try !fixture.send(LayerFixture.letter, .up, 30))
  #expect(try !fixture.send(LayerFixture.quote, .up, 40))
  #expect(!fixture.layer.awaitsSuppressedRelease)
  #expect(fixture.posted.isEmpty)
}

@MainActor
@Test func `Escape and layer use separate session opt-ins under the same v3 exclusion`() {
  let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
  let runtime = ModifierRemapRuntime(keyboard: KeyboardActivation(), isV3Running: { false })
  #expect(!runtime.isOptedIn && !runtime.isLayerOptedIn)
  // Cancel both watchers before they can load a document.
  runtime.enable(from: url)
  #expect(runtime.isOptedIn && !runtime.isLayerOptedIn)
  runtime.enableLayer(from: url)
  #expect(runtime.isOptedIn && runtime.isLayerOptedIn)
  runtime.disableLayer()
  #expect(runtime.isOptedIn && !runtime.isLayerOptedIn)
  runtime.disable()

  let blocked = ModifierRemapRuntime(keyboard: KeyboardActivation(), isV3Running: { true })
  blocked.enableLayer(from: url)
  #expect(!blocked.isLayerOptedIn)
  #expect(blocked.layerStatus.contains("Quit Keyboard Cowboy v3"))
}

@MainActor
@Test(arguments: ["com.zenangst.Keyboard-Cowboy", "com.zenangst.Keyboard-Cowboy.development"])
func `both v3 bundle identifiers block startup and turn off both runtimes on a late launch`(id: String) {
  var running: String?
  let runtime = ModifierRemapRuntime(keyboard: KeyboardActivation(), isV3Running: {
    ModifierRemapRuntime.hasRunningV3 { $0 == running }
  })
  let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
  running = id
  runtime.enable(from: url)
  runtime.enableLayer(from: url)
  #expect(!runtime.isOptedIn && !runtime.isLayerOptedIn)

  running = nil
  runtime.enable(from: url)
  runtime.enableLayer(from: url)
  #expect(runtime.isOptedIn && runtime.isLayerOptedIn)
  running = id
  runtime.checkForV3Launch()
  #expect(!runtime.isOptedIn && !runtime.isLayerOptedIn)
}

@MainActor
@Test func `workflow and remapping defaults persist independently and the launch flag does not persist`() throws {
  let suite = "ServicePreferencesTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let preferences = ServicePreferences(defaults: defaults)
  #expect(preferences.workflowsEnabled)
  #expect(!preferences.remappingRequested)
  preferences.requestRemappingForLaunch()
  #expect(preferences.remappingRequested)
  #expect(!ServicePreferences(defaults: defaults).remappingRequested)

  preferences.setWorkflowsEnabled(false)
  preferences.setRemappingEnabled(true)
  let reopened = ServicePreferences(defaults: defaults)
  #expect(!reopened.workflowsEnabled)
  #expect(reopened.remappingRequested)
  reopened.setRemappingEnabled(false)
  #expect(!ServicePreferences(defaults: defaults).workflowsEnabled)
  #expect(!ServicePreferences(defaults: defaults).remappingRequested)
}
