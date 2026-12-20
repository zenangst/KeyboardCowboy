import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@MainActor
struct ShellReviewDraftTests {
  @Test func `saved import shows exact source and consent stays local to the selected row`() async throws {
    try await withEditor { editor, location, saved in
      let revision = try #require(editor.renameDraft())
      let first = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      let second = try #require(editor.shellReviewDraft(revision, commandID: "second"))
      #expect(first.review.source.utf8.elementsEqual("  printf 'é'  \n\n".utf8))
      #expect(editor.canReviewActivation)
      #expect(InlineShellApproval.approvedSource(for: first.review, at: location) == nil)

      try editor.setShellApproval(true, for: first)
      #expect(InlineShellApproval.approvedSource(for: first.review, at: location) != nil)
      #expect(InlineShellApproval.approvedSource(for: second.review, at: location) == nil)
      #expect(editor.canReviewActivation)

      try editor.setShellApproval(false, for: first)
      #expect(InlineShellApproval.approvedSource(for: first.review, at: location) == nil)
      #expect(try ConfigurationReader.read(from: location.url) == saved.source)
    }
  }

  @Test func `review rejects approve and revoke when disk changed before the observer published`() async throws {
    try await withEditor { editor, location, saved in
      let revision = try #require(editor.renameDraft())
      let first = try #require(editor.shellReviewDraft(revision, commandID: "first"))
      try editor.setShellApproval(true, for: first)

      let changed = saved.source + Data("\n".utf8)
      try changed.write(to: location.url, options: .atomic)
      #expect(editor.matches(revision))
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(false, for: first)
      }
      let second = try #require(editor.shellReviewDraft(revision, commandID: "second"))
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try editor.setShellApproval(true, for: second)
      }

      let current = try ConfigurationReader.parse(changed)
      let firstCurrent = try #require(InlineShellApproval.review(
        in: current, at: location, workflow: revision.address, commandID: "first",
      ))
      let secondCurrent = try #require(InlineShellApproval.review(
        in: current, at: location, workflow: revision.address, commandID: "second",
      ))
      #expect(InlineShellApproval.approvedSource(for: firstCurrent, at: location) != nil)
      #expect(InlineShellApproval.approvedSource(for: secondCurrent, at: location) == nil)
    }
  }

  private func withEditor(
    _ check: (EditorConfiguration, ConfigurationLocation, ConfigurationDocument) throws -> Void,
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let legacy = home.appending(path: "legacy.json")
    try Data(#"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"workflow","name":"Workflow","commands":[
        {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"  printf 'é'  \n\n"}},"meta":{"id":"first",\#
    "name":"First","enabled":true}}},
        {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"  printf 'é'  \n\n"}},"meta":{"id":"second",\#
    "name":"Second","enabled":true}}}
      ]}
    ]}]}]
    """#.utf8).write(to: legacy)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let saved = try ConfigurationWriter.saveImport(imported, at: location)
    let editor = EditorConfiguration()
    let observer = Task { await editor.watchConfiguration(at: location) }
    defer { observer.cancel() }

    let deadline = ContinuousClock.now + .seconds(3)
    while editor.configurations.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    editor.selectWorkflow("workflow")
    try check(editor, location, saved)

    observer.cancel()
    await observer.value
  }
}
