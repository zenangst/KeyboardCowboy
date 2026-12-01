import Commands
@testable import HostInput
import Testing

private let keys: [Command.KeyboardSequence.Key] = [.init(keyCode: 0), .init(keyCode: 11), .init(keyCode: 8)]

@MainActor
@Test func fixedKeyboardSequenceSubmitsEachPairInOrder() async throws {
  var pairs: [UInt16] = []
  var sleeps = 0
  let submitted = try await HostInput.postSequence(keys, sleep: { sleeps += 1 }, stillFocused: { true }) {
    pairs.append($0.keyCode)
  }
  #expect(submitted)
  #expect(pairs == [0, 11, 8])
  #expect(sleeps == 2)
}

@MainActor
@Test func fixedKeyboardSequenceStopsWhenTheTargetChanges() async {
  var pairs: [UInt16] = []
  await #expect(throws: HostInput.SequenceFailure.focusChanged) {
    _ = try await HostInput.postSequence(keys, sleep: {}, stillFocused: { pairs.isEmpty }) {
      pairs.append($0.keyCode)
    }
  }
  #expect(pairs == [0])
}

@MainActor
@Test func fixedKeyboardSequenceDoesNotPostWithoutAnInitialTarget() async throws {
  let submitted = try await HostInput.postSequence(keys, sleep: {}, stillFocused: { false }) { _ in
    Issue.record("No key pairs should be posted")
  }
  #expect(!submitted)
}
