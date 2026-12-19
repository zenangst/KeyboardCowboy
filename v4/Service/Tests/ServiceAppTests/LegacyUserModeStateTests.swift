@testable import ServiceApp
import Testing

struct LegacyUserModeStateTests {
  private let first = LegacyUserModeState.Key(configurationID: "one", modeID: "shared")
  private let second = LegacyUserModeState.Key(configurationID: "one", modeID: "other")
  private let third = LegacyUserModeState.Key(configurationID: "two", modeID: "shared")

  @Test func `ending a menu session clears only menu-owned entries`() throws {
    var state = LegacyUserModeState()
    state.update(approvedModes: [first, third])
    try state.enterFromMenu(first)
    _ = try state.apply(.enable, to: third)
    try state.enterFromMenu(third)
    state.endMenuSession()
    #expect(state.enabledModes == [third])
    #expect(state.generation(first, enabled: true) == nil)
  }

  @Test func `inactive fallback expires across a mode cycle and never matches an unknown mode`() throws {
    var state = LegacyUserModeState()
    #expect(state.generation(first, enabled: false) == nil)
    state.update(approvedModes: [first, second])
    let original = try #require(state.generation(first, enabled: false))
    _ = try state.apply(.enable, to: second)
    #expect(state.generation(first, enabled: false) == original)
    _ = try state.apply(.enable, to: first)
    #expect(state.generation(first, enabled: false) == nil)
    _ = try state.apply(.disable, to: first)
    #expect(state.generation(first, enabled: false) != original)
  }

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
    let original = state

    state.update(approvedModes: [second, third])
    #expect(state.enabledModes == [third])
    #expect(state.generation(third, enabled: true) == original.generation(third, enabled: true))
    #expect(throws: LegacyUserModeState.Failure.unknownMode) {
      try state.apply(.toggle, to: first)
    }

    state.update(approvedModes: [first, second, third])
    #expect(state.enabledModes == [third])
    try _ = state.apply(.enable, to: first)
    #expect(state.generation(first, enabled: true) != original.generation(first, enabled: true))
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

  @Test func `a mode cycle invalidates an in-flight generation`() throws {
    var state = LegacyUserModeState()
    state.update(approvedModes: [first])
    let enabled = try #require(state.generation(first, enabled: false))

    try _ = state.apply(.enable, to: first)
    #expect(state.generation(first, enabled: true) != enabled)
    let active = try #require(state.generation(first, enabled: true))
    try _ = state.apply(.disable, to: first)
    #expect(state.generation(first, enabled: false) != active)
    try _ = state.apply(.enable, to: first)
    #expect(state.generation(first, enabled: true) != active)
  }
}
