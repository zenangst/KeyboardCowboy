import Carbon
@testable import ServiceApp
import Testing

@MainActor
struct TabSpotlightTests {
  @Test func `verified Spotlight dispatches one marked system shortcut`() throws {
    let space = CGKeyCode(kVK_Space)
    var events: [CGEvent] = []
    try TabHoldActions.dispatchSpotlight(binding: { (space, .maskCommand) }) { event, tap in
      #expect(tap == .cghidEventTap)
      events.append(event)
    }
    #expect(events.map(\.type) == [.keyDown, .keyUp])
    for event in events {
      #expect(event.flags == .maskCommand)
      #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(space))
      #expect(event.getIntegerValueField(.eventSourceUserData) == KeyboardActivation.syntheticSignature)
    }
  }

  @Test func `unavailable or reassigned Spotlight never posts`() {
    let bindings: [(CGKeyCode, CGEventFlags)?] = [
      nil, (CGKeyCode(kVK_ANSI_D), .maskCommand), (CGKeyCode(kVK_Space), [.maskCommand, .maskShift]),
    ]
    for binding in bindings {
      #expect(throws: (any Error).self) {
        try TabHoldActions.dispatchSpotlight(binding: { binding }) { _, _ in Issue.record("Unexpected system event") }
      }
    }
  }
}
