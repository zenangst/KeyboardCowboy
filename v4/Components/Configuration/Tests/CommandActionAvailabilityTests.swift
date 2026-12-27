import Commands
@testable import Configuration
import Testing

@Test func `command availability matches mutations for ambiguous locked and archived rows`() throws {
  let payload = LegacyJSON(#"{"future":"saved"}"#)
  let retired = ConfigurationDocument.CommandRow(
    id: "retired", name: "Archived", isEnabled: false, kind: "future", content: .unsupported, legacyPayload: payload,
  )
  let unresolved = ConfigurationDocument.CommandRow(
    id: "unresolved", name: "Unresolved", isEnabled: false, kind: nil,
    content: .unresolvedCommandLine(argument: "", metadata: .init(id: "unresolved")),
  )
  let details = ConfigurationDocument.CommandRow(
    id: "details", name: "Details", isEnabled: true, kind: nil,
    content: .openNotificationDetails(.init(id: "details")),
  )
  let rows = [
    actionRow("plain"), actionRow("disabled", enabled: false), actionRow("locked", metadataID: "elsewhere"),
    actionRow(""), actionRow("duplicate"), actionRow("duplicate"), retired, unresolved, details,
  ]
  let file = try #require(try EditorFixture.snapshot(commands: rows).file)
  try expectActionParity(
    file, duplicable: ["plain", "disabled", "details"], toggleable: ["plain", "disabled", "retired", "details"],
  )
}

@Test func `command availability preserves retained Workspace evidence position and bytes`() throws {
  let payload = LegacyJSON(#"{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":["@"]}}}}}"#)
  let retired = ConfigurationDocument.CommandRow(
    id: "evidence", name: "Saved evidence", isEnabled: false, kind: "bundledCommand",
    content: .unsupported, legacyPayload: payload,
  )
  let rows = [actionRow("before"), retired, actionRow("after")]
  var file = try #require(try EditorFixture.snapshot(commands: rows).file)
  file.configurations[0].groups[0].workflows[0].retainedWorkspaceEvidenceID = retired.id
  try expectActionParity(file, duplicable: ["after"], toggleable: ["before", "after"])
  file.configurations[0].groups[0].workflows[0].retainedWorkspaceEvidenceID = "missing"
  try expectActionParity(file, duplicable: [], toggleable: [])
}

private func actionRow(
  _ id: String, enabled: Bool = true, metadataID: String? = nil,
) -> ConfigurationDocument.CommandRow {
  let command = Command.Open(application: nil, path: "/", meta: .init(id: metadataID ?? id, isEnabled: enabled))
  return .init(id: id, name: id, isEnabled: nil, kind: "openCommand", content: .open(command))
}

private func expectActionParity(
  _ file: ConfigurationFile, duplicable: Set<String>, toggleable: Set<String>,
) throws {
  let address = EditorFixture.target
  let bytes = try file.encoded()
  let availability = file.commandActionAvailability(at: address)
  #expect(availability.duplicable == duplicable)
  #expect(availability.toggleable == toggleable)
  for row in try file.workflow(at: address).commands {
    var duplicate = file
    var toggle = file
    #expect(availability.duplicable.contains(row.id) == ((try? duplicate.duplicateCommand(row.id, at: address)) != nil))
    let setEnabled = try? toggle.setCommandEnabled(!row.isEffectivelyEnabled, commandID: row.id, at: address)
    #expect(availability.toggleable.contains(row.id) == (setEnabled != nil))
  }
  #expect(try file.encoded() == bytes)
}
