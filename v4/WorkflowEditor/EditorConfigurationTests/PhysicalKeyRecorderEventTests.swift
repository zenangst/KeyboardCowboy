import Testing
@testable import WorkflowEditor

struct PhysicalKeyRecorderEventTests {
  @Test func `recorder ignores repeats and unlabeled events without capturing`() {
    #expect(!PhysicalKeyRecorderEvent.shouldCaptureKeyDown(isRepeat: true, isLabeled: true, capturedKeyCode: nil))
    #expect(!PhysicalKeyRecorderEvent.shouldCaptureKeyDown(isRepeat: false, isLabeled: false, capturedKeyCode: nil))
    #expect(!PhysicalKeyRecorderEvent.shouldCaptureKeyDown(isRepeat: false, isLabeled: true, capturedKeyCode: 12))
    #expect(PhysicalKeyRecorderEvent.shouldCaptureKeyDown(isRepeat: false, isLabeled: true, capturedKeyCode: nil))
  }

  @Test func `recorder consumes only the key up paired with its captured key`() {
    #expect(PhysicalKeyRecorderEvent.shouldConsumeKeyUp(12, capturedKeyCode: 12))
    #expect(!PhysicalKeyRecorderEvent.shouldConsumeKeyUp(13, capturedKeyCode: 12))
    #expect(!PhysicalKeyRecorderEvent.shouldConsumeKeyUp(12, capturedKeyCode: nil))
  }
}
