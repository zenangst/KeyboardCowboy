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

  private func session(_ commands: [Row], trigger: String = "x") throws -> SnippetSession {
    var row = ConfigurationDocument.Workflow(id: "w", name: "", isEnabled: true, commands: commands)
    row.snippetBinding = .init(id: "s", text: trigger)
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
}

extension SnippetSessionTests {
  @Test func `overlapping input cannot start a fresh edit while an earlier delivery is pending`() async throws {
    let delayed = Row(
      id: "1", name: "", isEnabled: true, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: "x", meta: .init(delay: 60000, id: "1"))))),
    )
    let session = try session([delayed])
    let editor = Editor()
    let (commits, signal) = AsyncStream<Void>.makeStream()
    let first = Task {
      defer { signal.finish() }
      return try await session.receive(
        "x", in: editor.field, authorized: { _, _ in true },
        compareAndReplace: { field, range, input in
          let receipt = editor.replace(field, range, input)
          signal.yield()
          return receipt
        },
      )
    }
    defer { first.cancel() }
    var committed = commits.makeAsyncIterator()
    try #require(await committed.next() != nil)

    var authorizationAttempts = 0
    let overlapping = Task {
      try await session.receive("x", in: editor.field, authorized: { _, _ in
        authorizationAttempts += 1
        return true
      }, compareAndReplace: { field, range, input in
        let receipt = editor.replace(field, range, input)
        withUnsafeCurrentTask { $0?.cancel() }
        return receipt
      })
    }
    let handled = try? await overlapping.value
    first.cancel()

    #expect(handled == false)
    #expect(authorizationAttempts == 0)
    #expect(editor.edits.count == 1)
    await #expect(throws: CancellationError.self) { try await first.value }

    let before = editor.field
    let typed = editor.field.replace(ifCurrent: before, range: before.selection, with: "x")
    _ = try #require(typed)
    let continued = try await session.receive("x", in: editor.field, authorized: { _, _ in
      Issue.record("Continuation without an input boundary must not be authorized")
      return false
    }, compareAndReplace: editor.replace)
    #expect(!continued && editor.edits.count == 1)
  }

  @Test func `invalidation during the last edit throws instead of reporting an unhandled input`() async throws {
    let session = try session([text("1", "A")])
    let editor = Editor()
    var editAttempts = 0

    await #expect(throws: CancellationError.self) {
      try await session.receive(
        "x", in: editor.field, authorized: { _, _ in true },
        compareAndReplace: { field, range, input in
          editAttempts += 1
          let result = editor.replace(field, range, input)
          session.cancel()
          return result
        },
      )
    }

    #expect(editor.field.text == "🙂A!")
    #expect(editAttempts == 1 && editor.edits == [NSRange(location: 2, length: 1)])
  }

  @Test(arguments: ["focus", "process", "bundle", "explicit invalidation"])
  func `a pending prefix never follows an invalidated recipient`(_ change: String) async throws {
    let session = try session([text("1", "A")], trigger: "xy")
    let editor = Editor(trigger: "x")
    let start = editor.field
    var approvalAttempts = 0
    let authorize: (NativeSnippetMatcher.Match, Field) -> Bool = { _, _ in
      approvalAttempts += 1
      return true
    }
    let prefix = try await session.receive("x", in: start, authorized: authorize, compareAndReplace: editor.replace)
    #expect(!prefix)

    if change == "explicit invalidation" { session.cancel() }
    editor.field = .init(
      destination: .init(bundle: change == "bundle" ? "example.other" : start.destination.bundle,
                         focus: change == "focus" ? UUID() : start.destination.focus),
      processID: change == "process" ? 8 : start.processID, revision: UUID(),
      text: "🙂xy!", selection: NSRange(location: 4, length: 0),
    )
    let completed = try await session.receive("y", in: editor.field, authorized: authorize,
                                              compareAndReplace: editor.replace)
    #expect(!completed && approvalAttempts == 0 && editor.edits.isEmpty)
    #expect(editor.field.text == "🙂xy!")
  }

  @Test(arguments: [false, true])
  func `invalidation and task cancellation during authorization prevent any edit`(_ cancelTask: Bool) async throws {
    let session = try session([text("1", "A")])
    let editor = Editor()
    var editAttempts = 0
    let task = Task {
      try await session.receive("x", in: editor.field, authorized: { _, _ in
        if cancelTask {
          withUnsafeCurrentTask { $0?.cancel() }
        } else {
          session.cancel()
        }
        return true
      }, compareAndReplace: { field, range, input in
        editAttempts += 1
        return editor.replace(field, range, input)
      })
    }

    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(editAttempts == 0 && editor.edits.isEmpty && editor.field.text == "🙂x!")
  }

  @Test(arguments: ["denied", "compare refused", "invalid receipt"])
  func `failed scoped replacement neither retries nor falls back to a global snippet`(_ failure: String) async throws {
    var local = ConfigurationDocument.Workflow(id: "local", name: "", isEnabled: true, commands: [text("1", "L")])
    local.snippetBinding = .init(id: "ls", text: "x")
    var global = ConfigurationDocument.Workflow(id: "global", name: "", isEnabled: true, commands: [text("2", "G")])
    global.snippetBinding = .init(id: "gs", text: "x")
    var scoped = ConfigurationDocument.Group(id: "scoped", name: "", symbol: "", color: "", isEnabled: true,
                                             workflows: [local])
    scoped.applicationScope = .init(.allow(["example.editor"]), id: "scope")
    let unscoped = ConfigurationDocument.Group(id: "unscoped", name: "", symbol: "", color: "", isEnabled: true,
                                               workflows: [global])
    let session = try #require(SnippetSession(.init(id: "c", name: "", groups: [unscoped, scoped])))
    let editor = Editor()
    var claims = [String]()
    var editAttempts = 0
    let authorize: (NativeSnippetMatcher.Match, Field) -> Bool = { match, _ in
      claims.append(match.workflowID)
      return failure != "denied"
    }
    let replace: (Field, NSRange, String) -> Field? = { field, range, input in
      editAttempts += 1
      guard failure == "invalid receipt", editor.replace(field, range, input) != nil else { return nil }

      return field // The adapter committed once but did not return the committed revision.
    }

    await #expect(throws: CancellationError.self) {
      try await session.receive("x", in: editor.field, authorized: authorize, compareAndReplace: replace)
    }
    let committed = failure == "invalid receipt"
    #expect(editor.edits == (committed ? [NSRange(location: 2, length: 1)] : []))
    #expect(editor.field.text == (committed ? "🙂L!" : "🙂x!"))
    let field = editor.field
    let typed = editor.field.replace(ifCurrent: field, range: field.selection, with: "x")
    _ = try #require(typed)
    let replay = try await session.receive("x", in: editor.field, authorized: authorize, compareAndReplace: replace)

    #expect(!replay && claims == ["local"])
    #expect(editAttempts == (failure == "denied" ? 0 : 1))
    #expect(editor.edits.count == (committed ? 1 : 0))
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
          var attempts = [String]()
          for character in snippet.text {
            typed.append(character)
            editor.field = .init(
              destination: editor.field.destination, processID: 7, revision: UUID(), text: "🙂\(typed)!",
              selection: NSRange(location: 2 + typed.utf16.count, length: 0),
            )
            _ = try await session.receive(character, in: editor.field, authorized: { match, _ in
              attempts.append("authorize")
              return match.address == .init(configurationID: config.id, groupID: group.id, workflowID: row.id)
            }, compareAndReplace: { field, range, input in
              attempts.append("edit")
              return editor.replace(field, range, input)
            })
          }
          if row.commands.count == 1, case let .text(command) = row.commands[0].content,
             case let .insertText(text) = command.kind, text.actions.isEmpty {
            let matches = editor.field.text.utf8.elementsEqual("🙂\(text.input)!".utf8)
            #expect(matches && editor.edits.count == 1)
            #expect(attempts == ["authorize", "edit"])
            replacements += 1
          } else {
            #expect(editor.field.text.utf8.elementsEqual("🙂\(typed)!".utf8) && editor.edits.isEmpty)
            #expect(attempts.isEmpty)
            refused += 1
          }
        }
      }
    }
    #expect(replacements == 14 && refused == 20 && shadowed == 1)
  }
}
