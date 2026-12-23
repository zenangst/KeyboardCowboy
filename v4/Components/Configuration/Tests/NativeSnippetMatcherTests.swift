@testable import Configuration
import Foundation
import Testing

struct NativeSnippetMatcherTests {
  typealias Matcher = NativeSnippetMatcher
  let editor = Matcher.Destination(bundle: "example.editor", focus: UUID())

  private func group(_ id: String, text: String, scoped: Bool) -> ConfigurationDocument.Group {
    let command = ConfigurationDocument.CommandRow(
      id: id, name: "", isEnabled: true, kind: "keyboardSequence",
      content: .keyboardSequence(.init(keys: [.init(keyCode: 83)], meta: .init(id: id, name: ""))),
    )
    var row = ConfigurationDocument.Workflow(id: id, name: "", isEnabled: true, commands: [command])
    row.snippetBinding = .init(id: id, text: text)
    var group = ConfigurationDocument.Group(id: id, name: "", symbol: "", color: "", isEnabled: true, workflows: [row])
    if scoped { group.applicationScope = .init(.allow([editor.bundle]), id: id) }
    return group
  }

  @Test func `local wins regardless of order and unsupported scope never falls through`() throws {
    var local = group("local", text: "x", scoped: true)
    let global = group("global", text: "x", scoped: false)
    for groups in [[local, global], [global, local]] {
      let matcher = try #require(Matcher(.init(id: "c", name: "", groups: groups)))
      #expect(matcher.receive("x", at: editor, caret: 1)?.workflowID == "local")
      let other = Matcher.Destination(bundle: "example.other", focus: UUID())
      #expect(matcher.receive("x", at: other, caret: 1)?.workflowID == "global")
    }
    local.modeMemberships = []
    #expect(Matcher(.init(id: "c", name: "", groups: [global, local])) == nil)
  }

  @Test func `focus cancellation and mismatches invalidate a prefix`() throws {
    let groups = [group("local", text: "ab", scoped: true)]
    let matcher = try #require(Matcher(.init(id: "c", name: "", groups: groups)))
    for boundary: Character in [" ", "\t", "\u{1B}", "\u{8}", "\u{7F}"] {
      matcher.cancel()
      #expect(matcher.receive("a", at: editor, caret: 1) == nil)
      #expect(matcher.receive(boundary, at: editor, caret: 2) == nil)
      #expect(matcher.receive("b", at: editor, caret: 3) == nil)
      #expect(matcher.receive("a", at: editor, caret: 4) == nil)
      #expect(matcher.receive("b", at: editor, caret: 5) == nil)
      #expect(matcher.receive("a", at: editor, caret: 6) == nil)
      #expect(matcher.receive("b", at: editor, caret: 7) == nil)
    }
    matcher.cancel()
    #expect(matcher.receive("a", at: editor, caret: 1) == nil)
    #expect(matcher.receive("b", at: editor, caret: 4) == nil)
    #expect(matcher.receive("a", at: editor, caret: 1) == nil)
    #expect(matcher.receive("b", at: .init(bundle: editor.bundle, focus: UUID()), caret: 2) == nil)
  }

  @Test func `a deletion range is byte exact focus bound and single use even after failure`() throws {
    let groups = [group("local", text: "é", scoped: true)]
    let matcher = try #require(Matcher(.init(id: "c", name: "", groups: groups)))
    let caret = NSRange(location: 3, length: 0)
    for (target, text, selection) in [
      (editor, "🙂é!", NSRange(location: NSNotFound, length: 0)),
      (editor, "🙂é!", NSRange(location: 2, length: 1)),
      (editor, "xe\u{301}!", caret),
      (editor, "🙂éé!", NSRange(location: 4, length: 0)),
      (Matcher.Destination(bundle: editor.bundle, focus: UUID()), "🙂é!", caret),
      (editor, "🙂x!", caret),
    ] {
      let match = try #require(matcher.receive("é", at: editor, caret: 3))
      #expect(matcher.consume(match, at: target, text: text, selection: selection) == nil)
      #expect(matcher.consume(match, at: editor, text: "🙂é!", selection: caret) == nil)
    }
    let match = try #require(matcher.receive("é", at: editor, caret: 3))
    let range = matcher.consume(match, at: editor, text: "🙂é!", selection: caret)
    #expect(range == NSRange(location: 2, length: 1))
    #expect(matcher.consume(match, at: editor, text: "🙂é!", selection: caret) == nil)
    let cancelled = try #require(matcher.receive("é", at: editor, caret: 3))
    matcher.cancel()
    #expect(matcher.consume(cancelled, at: editor, text: "🙂é!", selection: caret) == nil)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `isolated snippets respect every scoped destination and first exact prefix`() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let document = try ConfigurationReader.load(from: URL(filePath: path))
    try #require(document.file?.requiresActivationReview == true)
    let config = try #require(document.configurations.first)
    let matcher = try #require(Matcher(config))
    var matches = 0, shadowed = 0, disabled = 0
    for group in config.groups {
      for row in group.workflows {
        guard let snippet = row.snippetBinding else { continue }
        guard case let .allow(bundles) = group.applicationRule else { throw CocoaError(.fileReadCorruptFile) }

        for bundle in bundles {
          let target = Matcher.Destination(bundle: bundle, focus: UUID())
          var typed = ""
          for character in snippet.text {
            typed.append(character)
            guard let match = matcher.receive(character, at: target, caret: typed.utf16.count) else { continue }

            try #require(group.isEnabled && row.isEnabled)
            let winner = try #require(group.workflows.first { $0.id == match.workflowID })
            try #require(winner.snippetBinding?.text.utf8.elementsEqual(typed.utf8) == true)
            let caret = NSRange(location: typed.utf16.count, length: 0)
            let range = matcher.consume(match, at: target, text: typed, selection: caret)
            #expect(range == NSRange(location: 0, length: caret.location))
            if match.workflowID == row.id { matches += 1 } else { shadowed += 1 }
            break
          }
          if !group.isEnabled { disabled += 1 }
        }
      }
    }
    #expect(matches == 34 && shadowed == 1 && disabled == 5)
  }
}
