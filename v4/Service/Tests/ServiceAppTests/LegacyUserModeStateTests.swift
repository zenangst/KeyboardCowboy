@testable import ServiceApp
import Testing

struct LegacyUserModeStateTests {
  private let first = LegacyUserModeState.Key(configurationID: "one", modeID: "shared")
  private let second = LegacyUserModeState.Key(configurationID: "one", modeID: "other")
  private let third = LegacyUserModeState.Key(configurationID: "two", modeID: "shared")

  @Test func `modes start off and change independently`() throws {
    var state = LegacyUserModeState()
    state.update(approvedModes: [first, second, third])
    #expect(state.enabledModes.isEmpty)

    #expect(try !state.apply(.disable, to: first))
    #expect(try state.apply(.enable, to: first))
    #expect(try !state.apply(.enable, to: first))
    #expect(try state.apply(.toggle, to: second))
    #expect(try state.apply(.enable, to: third))
    #expect(state.enabledModes == [first, second, third])

    #expect(try state.apply(.toggle, to: first))
    #expect(try state.apply(.disable, to: second))
    #expect(state.enabledModes == [third])
  }

  @Test func `approved reload keeps only surviving keys`() throws {
    var state = LegacyUserModeState()
    state.update(approvedModes: [first, third])
    try _ = state.apply(.enable, to: first)
    try _ = state.apply(.enable, to: third)

    state.update(approvedModes: [second, third])
    #expect(state.enabledModes == [third])
    #expect(throws: LegacyUserModeState.Failure.unknownMode) {
      try state.apply(.toggle, to: first)
    }

    state.update(approvedModes: [first, second, third])
    #expect(state.enabledModes == [third])
  }

  @Test func `losing approval or failing reload clears state before recovery`() throws {
    var state = LegacyUserModeState()
    state.update(approvedModes: [first])
    try _ = state.apply(.enable, to: first)

    state.update(approvedModes: nil)
    #expect(state.enabledModes.isEmpty)
    #expect(throws: LegacyUserModeState.Failure.unknownMode) {
      try state.apply(.enable, to: first)
    }

    state.update(approvedModes: [first])
    #expect(state.enabledModes.isEmpty)
  }
}
