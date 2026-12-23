import Commands
@testable import Configuration
import CryptoKit
import Foundation
import KeyCodeSystem
import Testing

extension InlineShellApprovalTests {
  @Test func `plans top level shell with row identity and excludes other origins`() async throws {
    let fixture = try Fixture()
    let (_, preview) = try await fixture.previewLegacy(
      Fixture.legacyPayload.replacingOccurrences(of: #""sh""#, with: #"{"shellScript":{}}"#),
    )
    var file = try #require(preview.document.file)
    try file.editWorkflow(at: Fixture.address) {
      $0.keyboardActivation = .init(keyCode: 42, modifiers: [.control])
      $0.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 42, modifiers: [.control]), .init(keyCode: 43, modifiers: []),
      ])
      $0.applicationActivationBundleID = "com.example.fixture"
    }
    let workflow = try file.workflow(at: Fixture.address)
    let support = file.executionSupport(for: workflow)
    guard case let .steps(steps) = support,
          case let .literalInlineShell(script, workflowID, commandID) = steps.first
    else {
      Issue.record("Expected a manual literal shell plan")
      return
    }

    #expect(workflowID == workflow.id)
    #expect(commandID == "first")
    #expect(script.source == .inline(Fixture.source))
    #expect(support.literalInlineShellCommandIDsRequiringApproval == ["first"])
    #expect(support.editorRunBlocker != nil)
    #expect(!workflow.hasOnlyRepeatableCommands)
    #expect(file.keyboardActivations().isEmpty)
    #expect(file.keyboardSequenceActivations().isEmpty)
    #expect(file.applicationActivation() == nil)
    #expect(file.activationReview().runnableWorkflows.isEmpty)
    #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id) == ["workflow"])

    try checkNestedAndLegacyShell(file, workflow: workflow, fixture: fixture)
  }

  private func checkNestedAndLegacyShell(
    _ original: ConfigurationFile, workflow: ConfigurationDocument.Workflow, fixture: Fixture,
  ) throws {
    var file = original
    let parent = ConfigurationDocument.Workflow(
      id: "parent", name: "Parent", isEnabled: true,
      commands: [.init(
        id: "call", name: "Call", isEnabled: true, kind: nil, content: .runWorkflow(.init(
          workflowID: workflow.id,
          meta: .init(id: "call"),
        )),
      )],
    )
    file.configurations[0].groups[0].workflows.append(parent)
    guard case .unsupported = file.executionSupport(for: parent) else {
      Issue.record("Nested shell must stay blocked")
      return
    }

    let oldRow = try #require(workflow.commands.first)
    try file.editWorkflow(at: Fixture.address) {
      $0.commands[0] = .init(
        id: oldRow.id, name: oldRow.name, isEnabled: true, kind: oldRow.kind, content: .unsupported,
        legacyPayload: .init(Fixture.legacyPayload),
      )
    }
    let olderDocument = try ConfigurationReader.parse(file.encoded())
    #expect(fixture.review(olderDocument) == nil)
    #expect(try file.workflow(at: Fixture.address)
      .executionSupport
      .literalInlineShellCommandIDsRequiringApproval
      .isEmpty)
  }

  @Test func `prior workflow output cannot become shell source interpolation`() async throws {
    let fixture = try Fixture()
    let dependent = #"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf '$result'"}},"meta":{"id":"second",\#
    "name":"Dependent","enabled":true}}}
    """#
    let (_, preview) = try await fixture.previewLegacy(Fixture.legacyPayload + "," + dependent)
    let file = try #require(preview.document.file)
    let workflow = try file.workflow(at: Fixture.address)
    guard case .unsupported = file.executionSupport(for: workflow) else {
      Issue.record("A legacy shell depending on host output must not be planned")
      return
    }
  }

  @Test func `approval binds location and fails closed for invalid store`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let review = try #require(fixture.review(document))
    try InlineShellApproval.approve(review, at: fixture.location)
    let override = try ConfigurationLocation.resolve(in: ["--configuration", fixture.location.url.path])
    #expect(InlineShellApproval
      .review(in: document, at: override, workflow: Fixture.address, commandID: "first") == nil)
    #expect(InlineShellApproval.approvedSource(for: review, at: override) == nil)

    let copy = try Fixture()
    try document.source.write(to: copy.location.url)
    try FileManager.default.copyItem(at: fixture.sidecar, to: copy.sidecar)
    let copied = try #require(copy.review(document))
    #expect(InlineShellApproval.approvedSource(for: copied, at: copy.location) == nil)
    #expect(throws: InlineShellApproval.Failure.wrongLocation) {
      try InlineShellApproval.approve(review, at: copy.location)
    }

    let invalid = Data("{}".utf8)
    try invalid.write(to: fixture.sidecar)
    #expect(InlineShellApproval.approvedSource(for: review, at: fixture.location) == nil)
    #expect(throws: InlineShellApproval.Failure.invalidStore) {
      try InlineShellApproval.approve(review, at: fixture.location)
    }
    #expect(try Data(contentsOf: fixture.sidecar) == invalid)
  }

  @Test func `exact source and policy are required even with the same row identity`() async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    let original = try #require(fixture.review(document))
    try InlineShellApproval.approve(original, at: fixture.location)

    let changedBytes = try Data(
      #require(String(data: document.source, encoding: .utf8)?
        .replacingOccurrences(of: "printf 'é'", with: "printf 'e\u{301}'")
        .utf8),
    )
    #expect(changedBytes != document.source)
    try changedBytes.write(to: fixture.location.url)
    let changed = try #require(fixture.review(ConfigurationReader.parse(changedBytes)))
    #expect(InlineShellApproval.approvedSource(for: changed, at: fixture.location) == nil)

    try document.source.write(to: fixture.location.url)
    let grant = try String(contentsOf: fixture.sidecar, encoding: .utf8)
    try Data(grant.replacingOccurrences(of: "literal-inline-shell", with: "other-policy").utf8)
      .write(to: fixture.sidecar)
    #expect(InlineShellApproval.approvedSource(for: original, at: fixture.location) == nil)
  }

  @Test(arguments: ["configuration", "group", "workflow", "row"])
  func `ambiguous addresses cannot be reviewed`(level: String) async throws {
    let fixture = try Fixture()
    let document = try await fixture.enroll(["first"])
    var file = try #require(document.file)
    switch level {
    case "configuration": file.configurations.append(file.configurations[0])
    case "group": file.configurations[0].groups.append(file.configurations[0].groups[0])
    case "workflow": file.configurations[0].groups[0].workflows.append(file.configurations[0].groups[0].workflows[0])
    default:
      try file.editWorkflow(at: Fixture.address) {
        $0.commands.append($0.commands[0])
      }
    }
    #expect(try fixture.review(ConfigurationReader.parse(file.encoded())) == nil)
  }
}
