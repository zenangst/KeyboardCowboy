import CoreGraphics
import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
@Test func `repeat playback prepares all non autorepeating downs and their ups before posting`() throws {
  let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil,
    syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  let edges = try KeyboardActivation.PlaybackEdges.prepare([
    (code: 1, flags: .maskCommand),
    (code: 2, flags: .maskShift),
  ], poster: poster)

  #expect(edges.downs.map(\.type) == [.keyDown, .keyDown])
  #expect(edges.downs.map { $0.getIntegerValueField(.keyboardEventAutorepeat) } == [0, 0])
  #expect(edges.downs.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [1, 2])
  #expect(edges.ups.map(\.type) == [.keyUp, .keyUp])
  #expect(edges.ups.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [1, 2])
}
