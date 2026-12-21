import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Writer = EditorFixture.Writer
private typealias Workflow = EditorFixture.Workflow
private let target = EditorFixture.target

private func savedOpen() -> Command.Open {
  Command.Open(
    application: .init(
      bundleIdentifier: "com.apple.Safari",
      bundleName: "Safari",
      displayName: "Saved Safari",
      path: "/Apps/Safari.app",
    ),
    path: "https://example.com/original",
    reuseBrowserTab: true,
    meta: .init(
      delay: 0.5,
      id: "open",
      name: "Original Open",
      isEnabled: false,
      notification: .capsule,
      variableName: "url",
    ),
  )
}

@Test func `editing Open preserves settings and legacy bytes and rejects a stale save`() async throws {
  let command = savedOpen()
  let envelope = try JSONEncoder().encode(["openCommand": command])
  let row = try ConfigurationDocument.CommandRow(
    id: "open", name: "Open Row", isEnabled: nil, kind: "openCommand",
    content: .open(command), legacyPayload: LegacyJSON(#require(String(data: envelope, encoding: .utf8))),
  )
  let opaque = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Opaque Row", isEnabled: true, kind: "future", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
  )
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row, opaque])
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: command.path, application: command.application)
  }
  #expect(noOp.document.source == original.source)

  let path = "file:///tmp/a%20file"
  let changed = try await Writer.prepareEdit(in: original) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: command.application)
  }
  let file = try #require(changed.document.file)
  let commands = try file.workflow(at: target).commands
  let edited = commands[0]
  guard case let .open(result) = edited.content else {
    Issue.record("Expected Open")
    return
  }

  #expect(result.path == path && result.reuseBrowserTab == true && result.meta == command.meta)
  #expect(result.application == command.application && result.application?.displayName == "Saved Safari")
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(commands[1]) == encoder.encode(opaque))
  #expect(file.requiresActivationReview)

  try await checkApplicationChanges(changed, row: row, path: path)
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try Writer.save(changed, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(noOp, at: location) }
  #expect(try Data(contentsOf: location.url) == changed.document.source)
}

private func checkApplicationChanges(
  _ changed: Writer.Edit, row: ConfigurationDocument.CommandRow, path: String,
) async throws {
  let cleared = try await Writer.prepareEdit(in: changed.document) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
  }
  let clearedRow = try #require(cleared.document.file).workflow(at: target).commands[0]
  let clearedCommand = try #require(clearedRow.editableOpenCommand)
  #expect(clearedCommand.application == nil)
  #expect(clearedCommand.reuseBrowserTab == true)
  #expect(clearedRow.legacyPayload?.source == row.legacyPayload?.source)

  let replaced = try await Writer.prepareEdit(in: cleared.document) {
    try $0.setOpenCommand(
      at: target,
      commandID: row.id,
      path: path,
      application: .init(
        bundleIdentifier: "com.example.editor",
        bundleName: "Editor",
        path: "/Editor.app",
      ),
    )
  }
  let replacedRow = try #require(replaced.document.file).workflow(at: target).commands[0]
  #expect(replacedRow.editableOpenCommand?.application?.bundleIdentifier == "com.example.editor")
  #expect(replacedRow.editableOpenCommand?.application?.path == "/Editor.app")
}

@Test func `Open edits reject invalid inputs and lossy legacy envelopes`() async throws {
  let command = Command.Open(path: "https://example.com/", meta: .init(id: "open", name: "Open"))
  let row = ConfigurationDocument.CommandRow(
    id: "open",
    name: "Open",
    isEnabled: true,
    kind: nil,
    content: .open(command),
  )
  let original = try EditorFixture.snapshot(commands: [row])
  for path in ["", "relative/path", "file://remote.example/path", "custom:value", "/tmp/a\0b"] {
    await #expect(throws: Writer.SaveError.invalidOpenDestination) {
      try await Writer.prepareEdit(in: original) {
        try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
      }
    }
  }
  await #expect(throws: Writer.SaveError.invalidOpenApplication) {
    try await Writer.prepareEdit(in: original) {
      try $0.setOpenCommand(
        at: target,
        commandID: row.id,
        path: "/tmp/file",
        application: .init(bundleIdentifier: "com.example.*", bundleName: "App", path: "/App.app"),
      )
    }
  }

  var lossy = row
  lossy.legacyPayload = LegacyJSON(#"""
  {"openCommand":{"path":"https://example.com/","meta":{"id":"open","name":"Open","enabled":true,\#
  "notification":"future"}}}
  """#)
  #expect(lossy.editableOpenCommand == nil)
  for commands in [[lossy], [row, row], Workflow.nextWindow.commands] {
    let readOnly = try EditorFixture.snapshot(commands: commands)
    await #expect(throws: Writer.SaveError.unsupportedOpenCommand) {
      try await Writer.prepareEdit(in: readOnly) {
        try $0.setOpenCommand(at: target, commandID: row.id, path: "/tmp/file", application: nil)
      }
    }
  }
}

@Test(arguments: ["before", "later", "disabled", "metadataDisabled", "invalid", "self"])
func `Open destinations use only earlier valid output producers`(producer: String) async throws {
  let command = Command.Open(path: "/tmp/original", meta: .init(id: "open", name: "Open", variableName: "result"))
  let row = ConfigurationDocument.CommandRow(
    id: "open",
    name: "Open",
    isEnabled: true,
    kind: "openCommand",
    content: .open(command),
  )
  let shortcut = Command.Shortcut(
    shortcutIdentifier: producer == "invalid" ? "" : "00000000-0000-0000-0000-000000000000",
    meta: .init(id: "shortcut", isEnabled: producer != "metadataDisabled", variableName: "result"),
  )
  let source = ConfigurationDocument.CommandRow(
    id: "shortcut", name: "Shortcut", isEnabled: producer != "disabled", kind: "runShortcut",
    content: .shortcut(shortcut),
  )
  let commands = switch producer {
  case "later": [row, source]
  case "self": [row]
  default: [source, row]
  }
  let original = try EditorFixture.snapshot(commands: commands)
  let path = "$result/file"
  if producer == "before" {
    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
    }
    let file = try #require(edit.document.file)
    #expect(file.editableOpenCommand(at: target, commandID: row.id)?.path == path)
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [target.workflowID])
    let noOp = try await Writer.prepareEdit(in: edit.document) {
      try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
    }
    #expect(noOp.document.source == edit.document.source)
  } else {
    await #expect(throws: Writer.SaveError.invalidOpenDestination) {
      try await Writer.prepareEdit(in: original) {
        try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: nil)
      }
    }
  }
}

@Test func `Safari reuse changes only for an explicit Safari web destination`() async throws {
  let safari = ApplicationCatalog.Application(
    bundleIdentifier: "com.apple.Safari",
    bundleName: "Safari",
    path: "/Safari.app",
  )
  let path = "https://example.com/?literal=$dollar"
  let command = Command.Open(application: safari, path: path, meta: .init(id: "open", name: "Open"))
  let row = ConfigurationDocument.CommandRow(
    id: "open",
    name: "Open",
    isEnabled: true,
    kind: "openCommand",
    content: .open(command),
  )
  let original = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
  let optedIn = try await Writer.prepareEdit(in: original) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: safari, reuseBrowserTab: true)
  }
  let file = try #require(optedIn.document.file)
  #expect(file.requiresActivationReview)
  #expect(file.editableOpenCommand(at: target, commandID: row.id)?.reuseBrowserTab == true)

  let ineligible: [(String, ApplicationCatalog.Application?)] = [
    ("$PASTEBOARD", safari),
    ("/tmp/a", safari),
    (path, nil),
  ]
  for (path, application) in ineligible {
    let edit = try await Writer.prepareEdit(in: optedIn.document) {
      try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: application, reuseBrowserTab: false)
    }
    let edited = edit.document.file?.editableOpenCommand(at: target, commandID: row.id)
    #expect(edited?.reuseBrowserTab == true)
    #expect(edited?.path == path && edited?.application == application)
  }
  let optedOut = try await Writer.prepareEdit(in: optedIn.document) {
    try $0.setOpenCommand(at: target, commandID: row.id, path: path, application: safari, reuseBrowserTab: false)
  }
  #expect(optedOut.document.file?.editableOpenCommand(at: target, commandID: row.id)?.reuseBrowserTab == false)
}
