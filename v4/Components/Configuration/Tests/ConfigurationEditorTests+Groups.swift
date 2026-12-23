@testable import Configuration
import KeyCodeSystem
import Testing

@Test func `compatibility scope claims cannot become lossy native rules`() {
  var group = ConfigurationDocument.Group(id: "g", name: "", symbol: "", color: "", isEnabled: true, workflows: [])
  for source in [
    #"{"bundleIdentifiers":["example.a"]}"#,
    #"{"id":null,"allowedBundleIdentifiers":["example.a"]}"#,
    #"{"id":3,"allowedBundleIdentifiers":["example.a"]}"#,
    #"{"allowedBundleIdentifiers":["example.a","example.a"]}"#,
  ] {
    group.rule = LegacyJSON(source)
    group.convertApplicationScope()
    #expect(group.applicationScope == nil && group.rule?.source == source)
    #expect(group.originalKeyboardScope.claims == ["example.a"])
  }
  #expect(group.applicationRule == nil)
  for source in [
    #"{"allowedBundleIdentifiers":[]}"#,
    #"{"allowedBundleIdentifiers":["*"]}"#,
    #"{"allowedBundleIdentifiers":["example.a"],"allowedBundleIdentifiers":["example.b"]}"#,
    #"{"id":"a","id":"b","allowedBundleIdentifiers":["example.a"]}"#,
    #"{"allowedBundleIdentifiers":["example.a"],"disallowedBundleIdentifiers":["example.b"]}"#,
  ] {
    group.rule = LegacyJSON(source)
    group.convertApplicationScope()
    #expect(group.applicationRule == nil && !group.originalKeyboardScope.supported)
    #expect(group.hasApplicationScope && group.rule?.source == source)
  }
}

@MainActor @Test func `native scope edits preserve rule identity and cannot widen mixed scopes`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let rule = LegacyJSON(#"{"id":"scope","allowedBundleIdentifiers":["example.b","example.a"]}"#)
  let group = ConfigurationDocument.Group(
    id: "g", name: "G", symbol: "", color: "", isEnabled: true, workflows: [], rule: rule,
  )
  let file = ConfigurationFile(configurations: [.init(id: "c", name: "C", groups: [group])])
  var native = try file.withholdingIncompleteWorkflows(layout: layout)
  let saved = try #require(ConfigurationReader.parse(native.encoded()).file?.configurations.first?.groups.first)
  #expect(saved.rule == nil && saved.hasApplicationScope && saved.applicationScope?.id == "scope")
  #expect(saved.applicationRule == .allow(["example.b", "example.a"]))
  #expect(saved.originalKeyboardScope.claims == ["example.a", "example.b"])
  native.requiresActivationReview = false
  try native.editGroup("g", in: "c", name: "G", icon: ("", ""), rule: .disallow(["example.a"]))
  try native.duplicateGroup("g", in: "c", withID: "copy")
  #expect(native.requiresActivationReview)
  for copy in native.configurations[0].groups {
    #expect(copy.applicationScope?.id == "scope" && copy.rule == nil)
    #expect(copy.originalKeyboardScope.excluded == ["example.a"] && !copy.originalKeyboardScope.supported)
  }
  native.configurations[0].groups[0].rule = rule
  #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(native.encoded()) }
}

@Test func `group edits preserve opaque rules unless scope is explicitly changed`() throws {
  var file = ConfigurationFile(configurations: [.init(id: "config", name: "Config", groups: [
    .init(
      id: "group", name: "Group", symbol: "folder", color: "#fff", isEnabled: true, workflows: [],
      rule: LegacyJSON(#"{"opaque":12345678901234567890}"#),
    ),
  ])], requiresActivationReview: false)
  let original = try #require(file.configurations[0].groups[0].rule?.source)
  try file.editGroup("group", in: "config", name: "Edited", icon: ("star", "#000"), rule: nil)
  #expect(file.configurations[0].groups[0].rule?.source == original)
  #expect(file.configurations[0].groups[0].symbol == "star")
  #expect(!file.requiresActivationReview)

  try file.editGroup("group", in: "config", name: "Edited", icon: ("star", "#000"),
                     rule: .allow(["com.example.App"]))
  #expect(file.configurations[0].groups[0].applicationRule == .allow(["com.example.App"]))
  #expect(file.requiresActivationReview)
}

@Test func `application rules map global scope and preserve scoped rule identifiers`() throws {
  var file = ConfigurationFile(configurations: [.init(id: "config", name: "Config", groups: [
    .init(id: "group", name: "Group", symbol: "folder", color: "#fff", isEnabled: true, workflows: []),
  ])], requiresActivationReview: false)
  #expect(file.configurations[0].groups[0].applicationRule == .all)

  try file.editGroup(
    "group", in: "config", name: "Group", icon: ("folder", "#fff"), rule: .allow(["com.example.App"]),
  )
  #expect(file.configurations[0].groups[0].rule?.source.contains("allowedBundleIdentifiers") == true)
  #expect(file.requiresActivationReview)

  var scoped = ConfigurationFile(configurations: [.init(id: "config", name: "Config", groups: [
    .init(
      id: "group", name: "Group", symbol: "folder", color: "#fff", isEnabled: true, workflows: [],
      rule: LegacyJSON(#"{"id":"saved-rule","allowedBundleIdentifiers":["com.example.App"]}"#),
    ),
  ])])
  try scoped.editGroup(
    "group", in: "config", name: "Group", icon: ("folder", "#fff"),
    rule: .disallow(["org.example.Other"]),
  )
  #expect(scoped.configurations[0].groups[0].rule?.source.contains(#""id":"saved-rule""#) == true)
  #expect(scoped.configurations[0].groups[0].applicationRule == .disallow(["org.example.Other"]))
  try scoped.editGroup("group", in: "config", name: "Group", icon: ("folder", "#fff"), rule: .all)
  #expect(scoped.configurations[0].groups[0].rule == nil)
  #expect(scoped.configurations[0].groups[0].applicationRule == .all)
}

@Test func `application rule edits reject inexact bundle identifiers without changing the group`() throws {
  var file = ConfigurationFile(configurations: [.init(id: "config", name: "Config", groups: [
    .init(
      id: "group", name: "Group", symbol: "folder", color: "#fff", isEnabled: true, workflows: [],
      rule: LegacyJSON(#"{"opaque":true}"#),
    ),
  ])])
  let original = file.configurations[0].groups[0]
  #expect(throws: ConfigurationWriter.SaveError.invalidGroupRule) {
    try file.editGroup(
      "group", in: "config", name: "Changed", icon: ("star", "#000"), rule: .allow(["not an id"]),
    )
  }
  #expect(file.configurations[0].groups[0].name == original.name)
  #expect(file.configurations[0].groups[0].rule?.source == original.rule?.source)
}

@Test func `workflow selection edits preserve order and internal references`() throws {
  let caller = EditorFixture.Workflow(
    id: "caller", name: "Caller", isEnabled: false, commands: [EditorFixture.workflowCall(to: "target")],
  )
  let snapshot = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), others: [caller])
  var file = try #require(snapshot.file)
  let ids: Set<String> = ["caller", "target"]
  try file.editWorkflows(ids, groupID: "group", configurationID: "config", edit: .duplicate)
  let copies = file.configurations[0].groups[0].workflows.suffix(2)
  #expect(copies.map(\.name) == ["Target Copy", "Caller Copy"])
  let target = try #require(copies.first)
  #expect(target.keyboardActivation == nil)
  #expect(file.workflowCallers(of: target.id).count == 1)
  #expect(file.workflowCallers(of: "target").count == 1)
  #expect(!file.requiresActivationReview)

  try file.appendGroup(id: "other", name: "Other", to: "config")
  try file.editWorkflows(ids, groupID: "group", configurationID: "config", edit: .move(to: "other"))
  #expect(file.requiresActivationReview)
  #expect(file.configurations[0].groups[1].workflows.map(\.id) == ["target", "caller"])
  #expect(file.configurations[0].groups[1].workflows.first?.keyboardActivation != nil)
  try file.editWorkflows(ids, groupID: "other", configurationID: "config", edit: .setEnabled(true))
  #expect(file.configurations[0].groups[1].workflows.map(\.isEnabled) == [true, true])
  try file.editWorkflows(ids, groupID: "other", configurationID: "config", edit: .delete)
  #expect(file.configurations[0].groups[1].workflows.isEmpty)
  #expect(file.workflowCallers(of: target.id).count == 1)
}

@Test func `stale selections and external callers reject the entire workflow edit`() throws {
  let caller = EditorFixture.Workflow(
    id: "caller", name: "Caller", isEnabled: false, commands: [EditorFixture.workflowCall(to: "target")],
  )
  var file = try #require(EditorFixture.snapshot(others: [caller]).file)
  #expect(throws: ConfigurationWriter.SaveError.workflowNotFound) {
    try file.editWorkflows(["caller", "missing"], groupID: "group", configurationID: "config", edit: .setEnabled(true))
  }
  let callers = file.workflowCallers(of: "target")
  #expect(throws: ConfigurationWriter.SaveError.workflowReferenced(callers)) {
    try file.editWorkflows(["target"], groupID: "group", configurationID: "config", edit: .delete)
  }
  let workflows = file.configurations[0].groups[0].workflows
  #expect(workflows.map(\.id) == ["target", "caller"])
  #expect(workflows.last?.isEnabled == false)
}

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
