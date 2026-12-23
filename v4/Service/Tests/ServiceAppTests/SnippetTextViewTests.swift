import AppKit
import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

@MainActor
struct SnippetTextViewTests {
  private typealias Field = SnippetSession.Field

  @MainActor private final class Destination {
    private let view = NSTextView(frame: .zero)
    private let destination = NativeSnippetMatcher.Destination(bundle: "example.editor", focus: UUID())
    private var revision = UUID()
    private(set) var edits = 0

    init() {
      view.string = "🙂x!"
      view.setSelectedRange(NSRange(location: 3, length: 0))
    }

    func snapshot() -> Field {
      .init(
        destination: destination, processID: 7, revision: revision,
        text: view.string, selection: view.selectedRange(),
      )
    }

    func replace(_ expected: Field, _ range: NSRange, with input: String) -> Field? {
      guard !Task.isCancelled, !view.hasMarkedText(), view.selectedRanges.count == 1,
            expected.destination == destination,
            expected.processID == 7, expected.revision == revision,
            expected.text.utf8.elementsEqual(view.string.utf8),
            expected.selection == view.selectedRange(),
            Range(range, in: view.string) != nil else { return nil }

      view.textStorage?.replaceCharacters(in: range, with: input)
      view.setSelectedRange(NSRange(location: range.location + input.utf16.count, length: 0))
      revision = UUID()
      edits += 1
      return snapshot()
    }

    func intervene() {
      view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "!")
      view.textStorage?.deleteCharacters(in: NSRange(location: 0, length: 1))
      view.setSelectedRange(NSRange(location: 3, length: 0))
      revision = UUID()
    }

    func markText() {
      view.setMarkedText(
        "x", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 2, length: 1),
      )
    }

    func resetTrigger() {
      view.string = "🙂x!"
      view.setSelectedRange(NSRange(location: 3, length: 0))
      revision = UUID()
    }
  }

  private func session(
    commands: [ConfigurationDocument.CommandRow]? = nil,
  ) throws -> SnippetSession {
    let commands = commands ?? [
      .init(
        id: "1", name: "", isEnabled: true, kind: "textCommand",
        content: .text(.init(kind: .insertText(.init(input: "done", meta: .init(id: "1"))))),
      ),
    ]
    var snippet = ConfigurationDocument.Workflow(
      id: "w", name: "", isEnabled: true, commands: commands,
    )
    snippet.snippetBinding = .init(id: "s", text: "x")
    let group = ConfigurationDocument.Group(
      id: "g", name: "", symbol: "", color: "", isEnabled: true, workflows: [snippet],
    )
    return try #require(SnippetSession(.init(id: "c", name: "", groups: [group])))
  }

  @Test func `permission is revocable and scoped to the captured destination`() async throws {
    let session = try session()
    let destination = Destination()
    let otherDestination = Destination()
    var permitted = true
    let authorize: (NativeSnippetMatcher.Match, Field) -> Bool = { _, field in
      permitted && field.destination == destination.snapshot().destination
    }

    await #expect(throws: CancellationError.self) {
      try await session.receive(
        "x", in: otherDestination.snapshot(), authorized: authorize,
        compareAndReplace: otherDestination.replace,
      )
    }
    #expect(otherDestination.snapshot().text == "🙂x!" && otherDestination.edits == 0)

    let completed = try await session.receive(
      "x", in: destination.snapshot(), authorized: authorize,
      compareAndReplace: destination.replace,
    )
    #expect(completed && destination.edits == 1)
    destination.resetTrigger()
    permitted = false
    await #expect(throws: CancellationError.self) {
      try await session.receive(
        "x", in: destination.snapshot(), authorized: authorize,
        compareAndReplace: destination.replace,
      )
    }
    #expect(destination.snapshot().text == "🙂x!" && destination.edits == 1)
  }

  @Test(arguments: ["Enter action", "Return sequence"])
  func `Enter behavior cannot replace or submit from a snippet`(_ behavior: String) async throws {
    let insertion = Command.Text.Insertion(
      input: "must not insert", mode: .instant,
      actions: behavior == "Enter action" ? [.insertEnter] : [],
      meta: .init(id: "1"),
    )
    var commands: [ConfigurationDocument.CommandRow] = [
      .init(id: "1", name: "", isEnabled: true, kind: "textCommand",
            content: .text(.init(kind: .insertText(insertion)))),
    ]
    if behavior == "Return sequence" {
      commands.append(.init(
        id: "2", name: "", isEnabled: true, kind: "keyboardSequence",
        content: .keyboardSequence(.init(keys: [.init(keyCode: 36)], meta: .init(id: "2"))),
      ))
    }
    let session = try session(commands: commands)
    let destination = Destination()
    let completed = try await session.receive(
      "x", in: destination.snapshot(), authorized: { _, _ in true },
      compareAndReplace: destination.replace,
    )

    #expect(!completed)
    #expect(destination.snapshot().text == "🙂x!")
    #expect(destination.edits == 0)
  }

  @Test func `replaces trigger in private text view`() async throws {
    let session = try session()
    let destination = Destination()
    let completed = try await session.receive(
      "x", in: destination.snapshot(), authorized: { _, _ in true },
      compareAndReplace: destination.replace,
    )

    #expect(completed)
    #expect(destination.snapshot().text == "🙂done!")
    #expect(destination.edits == 1)
  }

  @Test(arguments: ["intervening change", "marked text"])
  func `refuses stale or composing destination`(_ fault: String) async throws {
    let session = try session()
    let destination = Destination()
    let field = destination.snapshot()
    if fault == "intervening change" { destination.intervene() }
    if fault == "marked text" { destination.markText() }
    let current = destination.snapshot()
    try #require(current.text == field.text && current.selection == field.selection)
    try #require((current.revision == field.revision) == (fault == "marked text"))

    await #expect(throws: CancellationError.self) {
      try await session.receive(
        "x", in: field, authorized: { _, _ in true },
        compareAndReplace: destination.replace,
      )
    }
    #expect(destination.edits == 0)
  }
}
