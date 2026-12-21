@testable import Configuration
import Testing

@Test func `group copies keep internal calls local and leave activations on originals`() async throws {
  let caller = EditorFixture.Workflow(
    id: "caller", name: "Caller", isEnabled: false, commands: [EditorFixture.workflowCall(to: "target")],
  )
  let snapshot = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), others: [caller])
  let edit = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.duplicateGroup("group", in: "config", withID: "copy")
    try $0.moveGroup("group", in: "config", toOffset: 2)
  }
  var file = try #require(edit.document.file)
  let groups = file.configurations[0].groups
  try #require(groups.map(\.id) == ["copy", "group"])
  let copy = groups[0]
  #expect(copy.name == "Group Copy")
  #expect(copy.color == groups[1].color)
  try #require(copy.workflows.map(\.name) == ["Target", "Caller"])
  #expect(copy.workflows[0].keyboardActivation == nil)
  #expect(copy.workflows[0].id != "target")
  #expect(copy.workflows[0].commands[0].id != groups[1].workflows[0].commands[0].id)
  #expect(!copy.workflows[1].isEnabled)
  #expect(file.workflowCallers(of: copy.workflows[0].id).count == 1)
  #expect(file.workflowCallers(of: "target").count == 1)
  #expect(!file.requiresActivationReview)
  try file.moveGroup("group", in: "config", toOffset: 0)
  #expect(file.configurations[0].groups.first?.id == "group")
  try file.removeGroup("group", in: "config")
  #expect(file.configurations[0].groups.map(\.id) == ["copy"])
  #expect(file.requiresActivationReview)
}

@Test func `moving a preferred group preserves priority and deleting it requires review`() throws {
  var file = try #require(EditorFixture.snapshot().file)
  try file.appendGroup(id: "other", name: "Other", to: "config")
  file.configurations[0].preferredImportedKeyboardGroupIDs = ["group", "other"]
  try file.moveGroup("group", in: "config", toOffset: 2)
  #expect(file.configurations[0].preferredImportedKeyboardGroupIDs == ["group", "other"])
  #expect(!file.requiresActivationReview)
  try file.removeGroup("group", in: "config")
  #expect(file.configurations[0].preferredImportedKeyboardGroupIDs == ["other"])
  #expect(file.requiresActivationReview)
}

@Test func `ambiguous group and invalid drop leave the source intact`() throws {
  var file = try #require(EditorFixture.snapshot().file)
  #expect(throws: ConfigurationWriter.SaveError.groupNotFound) {
    try file.moveGroup("group", in: "config", toOffset: 2)
  }
  let original = file.configurations[0].groups[0]
  file.configurations[0].groups.append(original)
  #expect(throws: ConfigurationWriter.SaveError.groupNotFound) {
    try file.removeGroup("group", in: "config")
  }
  #expect(file.configurations[0].groups.map(\.id) == ["group", "group"])
}

@Test func `group deletion refuses external callers without modifying the document`() throws {
  var file = try #require(EditorFixture.snapshot().file)
  try file.appendGroup(id: "other", name: "Other", to: "config")
  file.configurations[0].groups[1].workflows = [
    .init(id: "caller", name: "Caller", isEnabled: false, commands: [EditorFixture.workflowCall(to: "target")]),
  ]
  let callers = file.workflowCallers(of: "target")
  #expect(throws: ConfigurationWriter.SaveError.workflowReferenced(callers)) {
    try file.removeGroup("group", in: "config")
  }
  #expect(file.configurations[0].groups.map(\.id) == ["group", "other"])
}

@Test func `command duplication creates an independent adjacent row and reviews activation`() async throws {
  let snapshot = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]))
  let target = EditorFixture.target
  let original = try #require(snapshot.file?.workflow(at: target).commands.first)
  let edit = try await ConfigurationWriter.prepareEdit(in: snapshot) {
    try $0.duplicateCommand(original.id, at: target)
  }
  let file = try #require(edit.document.file)
  let commands = try file.workflow(at: target).commands
  try #require(commands.count == 2)
  #expect(commands[0].id == original.id)
  #expect(commands[1].id != original.id)
  #expect(commands[1].name == original.name)
  #expect(!commands[1].hasConflictingIdentity)
  #expect(file.requiresActivationReview)
}
