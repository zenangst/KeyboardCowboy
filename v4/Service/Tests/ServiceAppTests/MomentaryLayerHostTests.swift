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
  var failed = false
  private let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
  private let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )

  init(held: Set<UInt16> = [], withEscape: Bool = false) throws {
    let configured = try #require(Remap.MomentaryLayer(sourceKeyCode: Self.quote, holdDuration: .milliseconds(200),
                                                       bindings: [.init(sourceKeyCode: Self.letter,
                                                                        targetKeyCode: Self.digit)]))
    #expect(MomentaryLayerInput.supports(configured))
    #expect(layer.replace(with: configured, flags: [], post: post))
    layer.reset(held: held)
    if withEscape {
      _ = escape.session.updateRule(.init(source: .escape, tapKeyCode: ModifierRemapInput.source,
                                          holdModifier: .leftControl, holdDuration: .milliseconds(200)))
    }
  }

  func post(_ edge: Remap.Event, _ flags: CGEventFlags, _ target: MomentaryLayerInput.Target) throws {
    struct Rejected: Error {}
    if edge.phase == failPosting { throw Rejected() }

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

  func send(_ key: UInt16, _ phase: Remap.Event.Phase, _ milliseconds: Int) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: phase != .up))
    event.flags = []
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: phase == .repeated ? 1 : 0)
    return router.route(event, type: event.type) { raw in
      let forwards = KeyboardActivation.route(raw) { physical in
        do {
          let result = try ModifierRemapRuntime.route(
            physical, at: .milliseconds(milliseconds), escape: &escape, escapeDelivery: &escapeDelivery,
            drainingEscape: false, layer: &layer, frontmost: { self.frontmost },
            postEscape: { self.postedEscape.append($0); _ = $1 }, postLayer: post,
          )
          failed = failed || result.failed
          return result.forwards
        } catch {
          Issue.record("Unexpected Escape routing failure: \(error)")
          return true
        }
      } match: { matched.append($0.keyCode) }
      return forwards ? .passThrough : .suppress
    } != nil
  }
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
    #expect(fixture.layer.replace(with: nil, flags: [], post: fixture.post))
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
