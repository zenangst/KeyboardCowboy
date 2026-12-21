import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = EditorFixture.Writer
private typealias Workflow = EditorFixture.Workflow
private typealias Chain = EditorFixture.Chain
private let target = EditorFixture.target

private func unboundWorkflow(_ chainTarget: Writer.WorkflowAddress) -> Workflow {
  Workflow(
    id: chainTarget.workflowID,
    name: "Chain",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
  )
}

@Test func `editor saves never replace newer bytes or recreate A deleted revision`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()

  let chainTarget = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "chain")
  let unbound = unboundWorkflow(chainTarget)
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 13, modifiers: [.control]), others: [unbound])
  try original.source.write(to: location.url)
  let staleChord = try await EditorFixture.shortcut(original, keyCode: 12)
  let staleChain = try await Writer.prepareEdit(in: original) {
    try $0.setKeyboardSequence(at: chainTarget, sequence: .init(chords: [
      .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: []),
    ]))
  }
  let staleCopy = try await Writer.prepareEdit(in: original) { try $0.duplicateWorkflow(at: target, withID: "copy") }
  let staleSource = try await Writer.prepareEdit(in: original) {
    try $0.setInputSource(at: chainTarget, commandID: nil, inputSourceID: "com.example.Layout:en-US")
  }
  let addition = try await Writer.prepareNextWindowWorkflow(in: original, configurationID: "config", groupID: "group")
  try Writer.save(addition.edit, at: location)
  for staleEdit in [staleChord, staleChain, staleCopy, staleSource] {
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(staleEdit, at: location) }
  }
  #expect(try Data(contentsOf: location.url) == addition.edit.document.source)
  #expect(addition.edit.document.configurations[0].groups[0].workflows.map(\.id) == [
    target.workflowID, chainTarget.workflowID, addition.address.workflowID,
  ])

  let copy = try await Writer.prepareEdit(in: addition.edit.document) { try $0.duplicateWorkflow(
    at: target,
    withID: "copy",
  ) }
  try Writer.save(copy, at: location)
  let saved = try #require(ConfigurationReader.load(from: location.url).file)
  #expect(saved.configurations[0].groups[0].workflows.last?.id == "copy")
  #expect(saved.keyboardActivations().map(\.workflowID) == [target.workflowID])
  #expect(!saved.requiresActivationReview)

  let freshSource = try await Writer.prepareEdit(in: copy.document) {
    try $0.setInputSource(at: chainTarget, commandID: nil, inputSourceID: "com.example.Layout:en-US")
  }
  try Writer.save(freshSource, at: location)
  #expect(try ConfigurationReader.load(from: location.url).source == freshSource.document.source)

  try FileManager.default.removeItem(at: location.url)
  for edit in [addition.edit, copy, staleSource, freshSource] {
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(edit, at: location) }
  }
  #expect(!FileManager.default.fileExists(atPath: location.url.path))
}

@Test func `initial creation is minimal and never overwrites A file that appears`() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  let first = try await Writer.prepareNextWindowWorkflow(in: nil, configurationID: "sample", groupID: "sample-group")
  let second = try await Writer.prepareNextWindowWorkflow(
    in: nil,
    configurationID: "other-sample",
    groupID: "other-group",
  )
  #expect(!FileManager.default.fileExists(atPath: location.url.path))

  let appeared = Data("external bytes".utf8)
  try appeared.write(to: location.url)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(first.edit, at: location) }
  #expect(try Data(contentsOf: location.url) == appeared)
  try FileManager.default.removeItem(at: location.url)

  async let firstSave = EditorFixture.save(first.edit, at: location)
  async let secondSave = EditorFixture.save(second.edit, at: location)
  let (firstResult, secondResult) = try await (firstSave, secondSave)
  #expect(firstResult != secondResult)
  let document = try ConfigurationReader.load(from: location.url)
  let configuration = try #require(document.configurations.first)
  let group = try #require(configuration.groups.first)
  #expect(document.source == (firstResult ? first.edit.document.source : second.edit.document.source))
  #expect(document.configurations.count == 1 && configuration.groups.count == 1 && group.workflows.count == 1)
  #expect(configuration.id != "sample" && group.id != "sample-group")
  #expect(group.workflows.first?.name == "Next Window" && group.workflows.first?.keyboardActivation == nil)
  #expect(document.file?.activationReview().runnableWorkflows.map(\.name) == ["Next Window"])
}

@Test func `add accepts empty owned configuration and refuses unknown or legacy JSON`() async throws {
  let empty = try ConfigurationReader
    .parse(Data(#"{"schemaVersion":1,"configurations":[],"requiresActivationReview":false}"#.utf8))
  let addition = try await Writer.prepareNextWindowWorkflow(in: empty, configurationID: nil, groupID: nil)
  let file = try #require(addition.edit.document.file)
  #expect(try file.workflow(at: addition.address).name == "Next Window")
  #expect(!file.requiresActivationReview)

  let noGroups = try ConfigurationReader.parse(ConfigurationFile(configurations: [
    .init(id: "config", name: "Existing Configuration", groups: []),
  ]).encoded())
  let firstGroup = try await Writer.prepareNextWindowWorkflow(in: noGroups, configurationID: "config", groupID: nil)
  #expect(firstGroup.edit.document.configurations.first?.name == "Existing Configuration")
  #expect(firstGroup.edit.document.configurations.first?.groups.first?.workflows.first?.name == "Next Window")

  let unknown = try ConfigurationReader.parse(Data(
    #"{"schemaVersion":1,"configurations":[],"requiresActivationReview":false,"unknown":true}"#.utf8,
  ))
  #expect(!Writer.isEditable(unknown))
  await #expect(throws: Writer.SaveError.unsupportedSource) {
    try await Writer.prepareNextWindowWorkflow(in: unknown, configurationID: nil, groupID: nil)
  }
  let legacy = try ConfigurationReader.parse(Data("[]".utf8))
  await #expect(throws: Writer.SaveError.importRequired) {
    try await Writer.prepareNextWindowWorkflow(in: legacy, configurationID: nil, groupID: nil)
  }
}
