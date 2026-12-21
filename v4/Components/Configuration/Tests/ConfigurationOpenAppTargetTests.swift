import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config",
  groupID: "group",
  workflowID: "workflow",
)
private let command = Command.Application(
  id: "app", name: "Custom App", application: .init(
    bundleIdentifier: "com.example.Missing", bundleName: "Example", displayName: "Example App",
    path: "/Missing/Example.app",
  ), modifiers: [.background, .onlyIfNotRunning, .waitForAppToLaunch], notification: .capsule,
)

@Test(arguments: [false, true])
func `Open App target edits preserve options and only require review for assigned workflows`(
  assigned: Bool,
) async throws {
  let envelope = try JSONEncoder().encode(["applicationCommand": command])
  let row = try appRow(legacyPayload: LegacyJSON(#require(String(data: envelope, encoding: .utf8))))
  let opaque = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Opaque", isEnabled: nil, kind: "future", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
  )
  let original = try appSnapshot([row, opaque], assigned: assigned)
  let originalRow = try #require(original.file).workflow(at: address).commands[0]
  let savedApp = try #require(originalRow.editableOpenAppCommand?.application)
  #expect(savedApp.bundleIdentifier == "com.example.Missing")
  #expect(savedApp.displayName == "Example App")
  let noOp = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setOpenAppTarget(at: address, commandID: row.id, application: savedApp)
  }
  #expect(noOp.document.source == original.source)

  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setOpenAppTarget(
      at: address, commandID: row.id, application: .init(
        bundleIdentifier: "com.example.Replacement", bundleName: savedApp.bundleName,
        displayName: savedApp.displayName, path: "/Applications/Example.app",
      ),
    )
  }
  let file = try #require(edit.document.file)
  let commands = try file.workflow(at: address).commands
  let updated = commands[0]
  let result = try #require(updated.editableOpenAppCommand)
  #expect(result.application.bundleIdentifier == "com.example.Replacement")
  #expect(result.application.path == "/Applications/Example.app")
  #expect(result.action == .open && result.modifiers == command.modifiers && result.meta == command.meta)
  #expect(updated.id == row.id && updated.name == row.name && updated.isEnabled == row.isEnabled && updated.kind == row
    .kind)
  #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(commands[1]) == encoder.encode(opaque))
  #expect(file.requiresActivationReview == assigned)
}

@Test func `Open App target edits reject lossy data and unsupported or ambiguous commands`() async throws {
  let data = try JSONEncoder().encode(command)
  let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var unknownModifier = fields
  unknownModifier["modifiers"] = command.modifiers.map(\.rawValue) + ["addToStage", "unknown"]
  var extraAppField = fields
  var appFields = try #require(fields["application"] as? [String: Any])
  appFields["future"] = true
  extraAppField["application"] = appFields
  for payload in [unknownModifier, extraAppField] {
    let data = try JSONSerialization.data(withJSONObject: ["applicationCommand": payload])
    let row = try appRow(legacyPayload: LegacyJSON(#require(String(data: data, encoding: .utf8))))
    #expect(row.editableOpenAppCommand == nil)
    try await expectUnsupported([row])
  }
  for action in [Command.Application.Action.close, .hide, .unhide, .peek] {
    var unsupported = command
    unsupported.action = action
    let row = appRow(unsupported)
    #expect(row.editableOpenAppCommand == nil)
    try await expectUnsupported([row])
  }
  var unsupported = command
  unsupported.modifiers = [.background, .switchSpace]
  #expect(appRow(unsupported).editableOpenAppCommand == nil)
  try await expectUnsupported([appRow(unsupported)])
  try await expectUnsupported([appRow(), appRow()])

  let original = try appSnapshot([appRow()])
  await #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setOpenAppTarget(
        at: address, commandID: "app",
        application: .init(bundleIdentifier: "com.example.*", bundleName: "Invalid", path: "/Invalid.app"),
      )
    }
  }
}

@Test(arguments: [Command.Application.Action.close, .hide, .unhide])
func `App action target edits preserve round-trippable legacy data and metadata`(
  _ action: Command.Application
    .Action,
) async throws {
  var previous = command
  previous.action = action
  previous.modifiers = []
  let envelope = try JSONEncoder().encode(["applicationCommand": previous])
  let row = try appRow(previous, legacyPayload: LegacyJSON(#require(String(data: envelope, encoding: .utf8))))
  let original = try appSnapshot([row], assigned: true)
  let target = ApplicationCatalog.Application(bundleIdentifier: "com.example.New", bundleName: "New", path: "/New.app")

  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setApplicationCommand(at: address, commandID: row.id, action: action, application: target)
  }
  let updated = try #require(edit.document.file).workflow(at: address).commands[0]
  let result = try #require(updated.editableApplicationCommand)
  #expect(result.action == action && result.application == target && result.modifiers.isEmpty)
  #expect(result.meta == previous.meta)
  #expect(updated.id == row.id && updated.name == row.name && updated.isEnabled == row.isEnabled && updated.kind == row
    .kind)
  #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
  #expect(edit.document.file?.requiresActivationReview == true)

  let lossyPayload = try LegacyJSON(#require(String(data: envelope, encoding: .utf8)?.replacingOccurrences(
    of: #""applicationCommand":{"#, with: #""applicationCommand":{"future":true,"#,
  )))
  let lossyRow = appRow(previous, legacyPayload: lossyPayload)
  let lossy = try appSnapshot([lossyRow])
  #expect(lossyRow.editableApplicationCommand == nil)
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedApplicationCommand) {
    try await ConfigurationWriter.prepareEdit(in: lossy) {
      try $0.setApplicationCommand(at: address, commandID: row.id, action: action, application: target)
    }
  }
}

@Test func `App actions reject Peek, non-open launch options, and changing the action of a saved command`(
) async throws {
  let original = try appSnapshot([appRow()])
  let target = command.application
  for action in [Command.Application.Action.close, .hide, .unhide, .peek] {
    var unsupported = command
    unsupported.action = action
    #expect(appRow(unsupported).editableApplicationCommand == nil)
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedApplicationCommand) {
      try await ConfigurationWriter.prepareEdit(in: original) {
        try $0.setApplicationCommand(
          at: address,
          commandID: nil,
          action: action,
          application: target,
          modifiers: [.hidden],
        )
      }
    }
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedApplicationCommand) {
      try await ConfigurationWriter.prepareEdit(in: original) {
        try $0.setApplicationCommand(at: address, commandID: "app", action: action, application: target)
      }
    }
  }
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedApplicationCommand) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setApplicationCommand(at: address, commandID: nil, action: .peek, application: target)
    }
  }
}

private func expectUnsupported(_ rows: [ConfigurationDocument.CommandRow]) async throws {
  let original = try appSnapshot(rows)
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedOpenAppCommand) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setOpenAppTarget(
        at: address, commandID: "app",
        application: .init(bundleIdentifier: "com.example.NewApp", bundleName: "New App", path: "/New.app"),
      )
    }
  }
}

private func appRow(
  _ command: Command.Application = command,
  legacyPayload: LegacyJSON? = nil,
) -> ConfigurationDocument.CommandRow {
  .init(
    id: "app",
    name: "App Row",
    isEnabled: nil,
    kind: "applicationCommand",
    content: .application(command),
    legacyPayload: legacyPayload,
  )
}

private func appSnapshot(
  _ rows: [ConfigurationDocument.CommandRow],
  assigned: Bool = false,
) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: rows)
  if assigned {
    workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  }
  let group = ConfigurationDocument.Group(
    id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: "config", name: "Config", groups: [group])], requiresActivationReview: false,
  )
  return try ConfigurationReader.parse(file.encoded())
}
