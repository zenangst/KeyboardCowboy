import AppKit
import Configuration
import HostInput
import MachPortSystem

extension KeyboardActivation {
  enum PlaybackEdges {
    typealias Output = (code: UInt16, flags: CGEventFlags)

    struct Held {
      let target: NSRunningApplication
      let launchDate: Date
      let flags: UInt64
      let delivery: HostInput.KeystrokeDelivery
      let outputs: [Output]
      let ups: [CGEvent]
    }

    static func prepare(
      _ outputs: [Output],
      poster: MachPortSystem.KeyboardEventPoster,
    ) throws -> (downs: [CGEvent], ups: [CGEvent]) {
      let downs = try outputs.map { try poster.createEvent(keyCode: $0.code, action: .down, flags: $0.flags) }
      let ups = try outputs.map { try poster.createEvent(keyCode: $0.code, action: .up, flags: $0.flags) }
      downs.forEach { $0.setIntegerValueField(.keyboardEventAutorepeat, value: 0) }
      return (downs, ups)
    }
  }

  func beginPlaybackEdges(
    route: ConfigurationFile.ImportedKeyboardRoute,
    event: MachPortSystem.InterceptedEvent, target: NSRunningApplication, physicalFlags: CGEventFlags,
  ) -> Bool {
    guard let key = PeekKey(event), event.type == .keyDown, !event.isRepeat, canPost(),
          isPhysicalPrefixEvent(event, app: target), Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
          let bundle = target.bundleIdentifier, route.matchesScope(bundle),
          let layout = originalLayout, let playback = route.generatedKeyboardSequence?.layoutPlayback,
          let outputs = try? HostInput.resolveLayoutKeys(
            playback,
            lookup: { layout.keyCode(for: $0.label, expectedFixedCode: $0.expectedKeyCode) },
          ),
          let flags = Self.signature(for: event)?.flags, let launchDate = target.launchDate else { return false }

    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: event.eventSource,
      syntheticSignature: Self.syntheticSignature,
    )
    let delivery = playbackDelivery()
    guard let edges = try? PlaybackEdges.prepare(outputs, poster: poster), frontmost() == target else { return false }

    cancelTextSearch()
    playbackEdges[key] = .init(
      target: target,
      launchDate: launchDate,
      flags: flags,
      delivery: delivery,
      outputs: outputs,
      ups: edges.ups,
    )
    edges.downs.forEach { postPlaybackEvent($0, target, delivery) }
    RunDiagnostics.active?.record("playback pressed")
    return true
  }

  func receivePlaybackEdges(
    _ event: MachPortSystem.InterceptedEvent, remap: (MachPortSystem.InterceptedEvent) -> Bool,
    physicalFlags: CGEventFlags,
    layoutIsCurrent: (KeyboardActivation) -> Bool = { $0.originalLayout?.isCurrent == true },
  ) -> Bool {
    guard !playbackEdges.isEmpty, let key = PeekKey(event), let held = playbackEdges[key],
          event.type == .keyDown || event.type == .keyUp else { return false }
    guard frontmost() == held.target, !held.target.isTerminated, held.target.launchDate == held.launchDate,
          !secureInput(), canPost(), layoutIsCurrent(self)
    else {
      releasePlaybackEdges()
      return true
    }

    if event.type == .keyUp {
      playbackEdges.removeValue(forKey: key)
      _ = remap(event)
      postPlaybackUps(held)
      return true
    }
    guard event.isRepeat,
          remap(event), playbackEdges[key] != nil, Self.trustedModifiers(physicalFlags, mapped: event.event.flags),
          Self.signature(for: event)?.flags == held.flags else { return true }

    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: event.eventSource,
      syntheticSignature: Self.syntheticSignature,
    )
    guard let downs = try? held.outputs
      .map({ try poster.createEvent(keyCode: $0.code, action: .down, flags: $0.flags) }) else { return true }

    for down in downs {
      // v3 preserves the repeat bit for one output, but clears it for a sequence.
      down.setIntegerValueField(.keyboardEventAutorepeat, value: downs.count == 1 ? 1 : 0)
      postPlaybackEvent(down, held.target, held.delivery)
    }
    return true
  }

  private func postPlaybackUps(_ held: PlaybackEdges.Held) {
    guard !secureInput(), canPost(), !held.target.isTerminated, held.target.launchDate == held.launchDate
    else { return }

    let delivery: HostInput.KeystrokeDelivery = frontmost() == held.target ? held.delivery : .originalApp
    held.ups.forEach { postPlaybackEvent($0, held.target, delivery) }
    RunDiagnostics.active?.record("playback released")
  }

  func releasePlaybackEdges() {
    guard !playbackEdges.isEmpty else { return }

    for held in playbackEdges.values {
      postPlaybackUps(held)
    }
    playbackEdges.removeAll()
  }
}
