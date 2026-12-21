@testable import Configuration
import Testing

private typealias Writer = EditorFixture.Writer
private typealias Workflow = EditorFixture.Workflow
private let target = EditorFixture.target

@Test func `drag command move inserts at destination and requires activation review`() async throws {
  let first = Workflow.nextWindow.commands[0]
  let second = Workflow.nextWindow.commands[0]
  let original = try EditorFixture.snapshot(
    chord: .init(keyCode: 12, modifiers: [.control]),
    commands: [first, second],
  )
  let unchanged = try await Writer.prepareEdit(in: original) {
    try $0.moveCommand(first.id, toOffset: 1, at: target)
  }
  #expect(unchanged.document.source == original.source)
  let moved = try await Writer.prepareEdit(in: original) {
    try $0.moveCommand(first.id, toOffset: 2, at: target)
  }

  #expect(try moved.document.file?.workflow(at: target).commands.map(\.id) == [second.id, first.id])
  #expect(moved.document.file?.requiresActivationReview == true)
  let restored = try await Writer.prepareEdit(in: moved.document) {
    try $0.moveCommand(first.id, toOffset: 0, at: target)
  }
  #expect(try restored.document.file?.workflow(at: target).commands.map(\.id) == [first.id, second.id])
}
