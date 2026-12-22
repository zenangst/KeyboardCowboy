import Testing
@testable import WorkflowEditor

@Test func `command editor placement preserves command identity`() {
  #expect(
    DetailSplit.CommandsSection.EditorPlacement.resolve(
      commandID: "command-1", hasDraft: true, isStale: false,
    ) == .command("command-1"),
  )
}

@Test func `command editor placement distinguishes new stale and absent drafts`() {
  #expect(
    DetailSplit.CommandsSection.EditorPlacement.resolve(
      commandID: nil, hasDraft: true, isStale: false,
    ) == .newCommand,
  )
  #expect(
    DetailSplit.CommandsSection.EditorPlacement.resolve(
      commandID: "command-1", hasDraft: true, isStale: true,
    ) == .stale,
  )
  #expect(
    DetailSplit.CommandsSection.EditorPlacement.resolve(
      commandID: nil, hasDraft: false, isStale: false,
    ) == .none,
  )
}
