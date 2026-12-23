import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import Testing

@MainActor
struct SnippetSessionTests {
  typealias Field = SnippetSession.Field
  typealias Row = ConfigurationDocument.CommandRow

  @MainActor final class Editor {
    var field: Field
    var edits = [NSRange]()

    init(bundle: String = "example.editor", trigger: String = "x") {
      field = .init(
        destination: .init(bundle: bundle, focus: UUID()), processID: 7, revision: UUID(),
        text: "🙂\(trigger)!", selection: NSRange(location: 2 + trigger.utf16.count, length: 0),
      )
    }

    func replace(_ expected: Field, _ range: NSRange, _ text: String) -> Field? {
      guard let result = field.replace(ifCurrent: expected, range: range, with: text) else { return nil }

      edits.append(range)
      return result
    }
  }

  private func text(_ id: String, _ input: String, enabled: Bool = true) -> Row {
    .init(
      id: id, name: "", isEnabled: enabled, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: input, meta: .init(id: id))))),
    )
  }

  private func session(_ commands: [Row]) throws -> SnippetSession {
    var row = ConfigurationDocument.Workflow(id: "w", name: "", isEnabled: true, commands: commands)
    row.snippetBinding = .init(id: "s", text: "x")
    row.execution = "concurrent"
    let group = ConfigurationDocument.Group(id: "g", name: "", symbol: "", color: "", isEnabled: true, workflows: [row])
    return try #require(SnippetSession(.init(id: "c", name: "", groups: [group])))
  }

  @Test func `first edit replaces only the trigger and following enabled commands run in order`() async throws {
    let session = try session([text("1", "e\u{301}"), text("2", "skip", enabled: false), text("3", "🙂")])
    let editor = Editor()
    let completed = try await session.receive("x", in: editor.field, authorized: { match, _ in
      match.address == .init(configurationID: "c", groupID: "g", workflowID: "w") &&
        match.insertions?.map(\.meta.id) == ["1", "3"]
    }, compareAndReplace: editor.replace)
    #expect(completed && editor.field.text.utf8.elementsEqual("🙂e\u{301}🙂!".utf8))
    #expect(editor.edits == [NSRange(location: 2, length: 1), NSRange(location: 4, length: 0)])
  }

  @Test(arguments: [
    "denied", "focus", "revision", "revoked", "cancel", "task", "changed result", "lost focus", "process",
  ])
  func `stale or cancelled edits stop without replaying the first edit`(_ fault: String) async throws {
    let session = try session([text("1", "A"), text("2", "B")])
    let editor = Editor()
    let original = editor.field
    let task = Task {
      try await session.receive("x", in: original, authorized: { _, field in
        if fault == "focus" || (fault == "lost focus" && !editor.edits.isEmpty) || fault == "process" {
          editor.field = .init(
            destination: fault == "process" ? field.destination : Editor().field.destination,
            processID: fault == "process" ? 8 : field.processID, revision: field.revision,
            text: field.text, selection: field.selection,
          )
        }
        if fault == "revision" {
          editor.field = .init(
            destination: field.destination, processID: field.processID, revision: UUID(),
            text: field.text, selection: field.selection,
          )
        }
        return fault != "denied" && (fault != "revoked" || editor.edits.isEmpty)
      }, compareAndReplace: { field, range, input in
        let result = editor.replace(field, range, input)
        if fault == "cancel" { session.cancel() }
        if fault == "task" { withUnsafeCurrentTask { $0?.cancel() } }
        if fault == "changed result" { return Editor().field }
        return result
      })
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let untouched = ["denied", "focus", "process", "revision"].contains(fault)
    #expect(editor.edits.count == (untouched ? 0 : 1))
    #expect(editor.field.text == (untouched ? "🙂x!" : "🙂A!"))
  }

  @Test func `denial does not turn the next character into a new word`() async throws {
    let session = try session([text("1", "A")])
    let editor = Editor()
    let field = editor.field
    await #expect(throws: CancellationError.self) {
      try await session.receive("x", in: field, authorized: { _, _ in false }, compareAndReplace: editor.replace)
    }
    editor.field = .init(
      destination: field.destination, processID: field.processID, revision: UUID(),
      text: "🙂xx!", selection: NSRange(location: 4, length: 0),
    )
    let ran = try await session.receive("x", in: editor.field, authorized: { _, _ in true },
                                        compareAndReplace: editor.replace)
    #expect(!ran && editor.edits.isEmpty)
  }

  @Test func `submission or variable in a later command blocks the entire edit`() async throws {
    let enter = Row(
      id: "2", name: "", isEnabled: true, kind: "keyboardSequence",
      content: .keyboardSequence(.init(keys: [.init(keyCode: 36)], meta: .init(id: "2"))),
    )
    for tail in [enter, text("2", "$SELECTED_TEXT"), text("2", "line\n"), text("1", "duplicate")] {
      let session = try session([text("1", "never"), tail])
      let editor = Editor()
      let ran = try await session.receive("x", in: editor.field, authorized: { _, _ in true },
                                          compareAndReplace: editor.replace)
      #expect(!ran && editor.edits.isEmpty)
    }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `pending snippet plans replace only literal text in an isolated editor`() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let document = try ConfigurationReader.load(from: URL(filePath: path))
    try #require(document.file?.requiresActivationReview == true && document.configurations.count == 1)
    let config = document.configurations[0]
    let session = try #require(SnippetSession(config))
    var replacements = 0, refused = 0, shadowed = 0
    for group in config.groups where group.isEnabled {
      for row in group.workflows where row.isEnabled {
        guard let snippet = row.snippetBinding else { continue }
        guard case let .allow(bundles) = group.applicationRule else { throw CocoaError(.fileReadCorruptFile) }

        if group.workflows.contains(where: {
          guard $0.isEnabled, $0.id != row.id, let other = $0.snippetBinding else { return false }

          return snippet.text.utf8.starts(with: other.text.utf8)
        }) {
          shadowed += bundles.count
          continue
        }
        for bundle in bundles {
          let editor = Editor(bundle: bundle, trigger: "")
          var typed = ""
          for character in snippet.text {
            typed.append(character)
            editor.field = .init(
              destination: editor.field.destination, processID: 7, revision: UUID(), text: "🙂\(typed)!",
              selection: NSRange(location: 2 + typed.utf16.count, length: 0),
            )
            _ = try await session.receive(character, in: editor.field, authorized: { match, _ in
              match.address == .init(configurationID: config.id, groupID: group.id, workflowID: row.id)
            }, compareAndReplace: editor.replace)
          }
          if row.commands.count == 1, case let .text(command) = row.commands[0].content,
             case let .insertText(text) = command.kind, text.actions.isEmpty {
            let matches = editor.field.text.utf8.elementsEqual("🙂\(text.input)!".utf8)
            #expect(matches && editor.edits.count == 1)
            replacements += 1
          } else {
            let unchanged = editor.field.text.utf8.elementsEqual("🙂\(typed)!".utf8)
            #expect(unchanged && editor.edits.isEmpty)
            refused += 1
          }
        }
      }
    }
    #expect(replacements == 14 && refused == 20 && shadowed == 1)
  }
}
