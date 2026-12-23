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
private let target = ApplicationCatalog.Application(
  bundleIdentifier: "com.example.Editor", bundleName: "Editor", displayName: "Example Editor",
  path: "/Missing/Editor.app",
)

@Test(arguments: [false, true])
func `new Menu Bar paths round trip as manual steps`(assigned: Bool) async throws {
  let original = try menuSnapshot([], assigned: assigned)
  let tokens: [Command.MenuBar.Token] = [
    .menuItem(name: " File "), .menuItems(name: "Export › More…", fallbackName: " Save a Copy "),
    .menuItem(name: "File"),
  ]
  let application = assigned ? target : nil
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setMenuBar(at: address, commandID: nil, tokens: tokens, application: application)
  }
  var file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.first)
  let path = try #require(row.editableMenuBarCommand)
  #expect(path.tokens == tokens)
  #expect(row.id == path.meta.id && row.isEnabled == true && row.name == "Menu Bar")
  #expect(file.requiresActivationReview == assigned)
  file.requiresActivationReview = false
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)

  guard case let .steps(steps) = file.executionSupport(for: workflow),
        case let .menuBar(command) = steps.first
  else {
    Issue.record("Expected a saved manual Menu Bar step")
    return
  }

  #expect(command.tokens == tokens)
  #expect(command.application == application)
}

private func savedMenuCommand() -> Command.MenuBar {
  Command.MenuBar(
    application: target, tokens: [.menuItem(name: "File"), .menuItems(name: "Coffee", fallbackName: "Caf\u{e9}")],
    meta: .init(
      delay: 12,
      id: "menu",
      name: "Custom Command",
      isEnabled: false,
      notification: .capsule,
      variableName: "picked",
    ),
  )
}

@Test func `Menu Bar edits preserve metadata and opaque data across repeated saves`() async throws {
  let command = savedMenuCommand()
  let legacy = try legacyEnvelope(command)
  let row = menuRow(command, legacy: legacy)
  let opaque = ConfigurationDocument.CommandRow(
    id: "opaque", name: "Opaque", isEnabled: nil, kind: "future", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
  )
  let original = try menuSnapshot([opaque, row], assigned: true)

  let noOp = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setMenuBar(at: address, commandID: row.id, tokens: command.tokens, application: target)
  }
  #expect(noOp.document.source == original.source)

  let fallbackTitle = "Cafe\u{301}"
  let tokens: [Command.MenuBar.Token] = [
    .menuItem(name: "File"),
    .menuItems(name: "Coffee", fallbackName: fallbackTitle),
  ]
  let refreshedTarget = ApplicationCatalog.Application(
    bundleIdentifier: target.bundleIdentifier, bundleName: target.bundleName, displayName: "Different Name",
    path: target.path,
  )
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setMenuBar(at: address, commandID: row.id, tokens: tokens, application: refreshedTarget)
  }
  let file = try #require(edit.document.file)
  let rows = try file.workflow(at: address).commands
  let updated = rows[1]
  let path = try #require(updated.editableMenuBarCommand)
  let last = try #require(path.tokens.last)
  guard case let .menuItems(primary, fallback) = last else {
    Issue.record("Expected a primary and fallback title")
    return
  }

  #expect(primary == "Coffee")
  #expect(fallback.utf8.elementsEqual(fallbackTitle.utf8))
  #expect(path.meta == command.meta)
  #expect(path.application?.displayName == target.displayName)
  #expect(updated.id == row.id && updated.name == row.name && updated.isEnabled == row.isEnabled && updated.kind == row
    .kind)
  #expect(updated.legacyPayload?.source == legacy.source)
  #expect(file.requiresActivationReview)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  #expect(try encoder.encode(rows[0]) == encoder.encode(opaque))

  try await checkClearedMenu(edit, row: row, legacy: legacy)
}

private func checkClearedMenu(
  _ edit: ConfigurationWriter.Edit, row: ConfigurationDocument.CommandRow, legacy: LegacyJSON,
) async throws {
  let plainTokens: [Command.MenuBar.Token] = [.menuItem(name: "File"), .menuItem(name: "Coffee")]
  let cleared = try await ConfigurationWriter.prepareEdit(in: edit.document) {
    try $0.setMenuBar(at: address, commandID: row.id, tokens: plainTokens, application: nil)
  }
  let clearedRow = try #require(cleared.document.file).workflow(at: address).commands[1]
  let clearedPath = try #require(clearedRow.editableMenuBarCommand)
  #expect(clearedPath.tokens == plainTokens)
  #expect(clearedPath.application == nil)
  #expect(clearedRow.legacyPayload?.source == legacy.source)
}

@Test func `Menu Bar edits reject invalid paths and lossy legacy payloads`() throws {
  let meta = savedMenuCommand().meta
  let plain = Command.MenuBar(tokens: [.menuItem(name: "New Window")], meta: meta)
  let fallback = Command.MenuBar(tokens: [.menuItems(name: "New Window", fallbackName: "New")], meta: meta)
  let invalid = Command.MenuBar(tokens: [.menuItems(name: "New Window", fallbackName: "")], meta: meta)
  let unrelated = Command.MenuBar(tokens: plain.tokens, meta: .init(id: "other"))
  let opaque = try legacyEnvelope(fallback).source.replacingOccurrences(
    of: #""name":"New Window""#, with: #""name":"New Window","future":true"#,
  )
  let rows = try [
    [menuRow(invalid)],
    [menuRow(plain, legacy: legacyEnvelope(unrelated))],
    [menuRow(plain, legacy: legacyEnvelope(invalid))],
    [menuRow(fallback, legacy: LegacyJSON(opaque))],
    [menuRow(plain), menuRow(plain)],
  ]
  #expect(rows.dropLast().allSatisfy { $0[0].editableMenuBarCommand == nil })
  for commands in rows {
    var file = try #require(menuSnapshot(commands).file)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedMenuBarCommand) {
      try file.setMenuBar(
        at: address,
        commandID: "menu",
        tokens: [.menuItem(name: "Edit"), .menuItem(name: "Copy")],
        application: nil,
      )
    }
  }
}

@Test(arguments: [
  [] as [Command.MenuBar.Token],
  [.menuItem(name: "\t  ")],
  [.menuItem(name: "File"), .menuItem(name: "")],
  [.menuItems(name: "", fallbackName: "Open")],
  [.menuItems(name: "Open", fallbackName: " \n\t")],
])
func `Menu Bar rejects empty paths and blank segments`(tokens: [Command.MenuBar.Token]) throws {
  var file = try #require(menuSnapshot([]).file)
  #expect(throws: ConfigurationWriter.SaveError.invalidMenuBarPath) {
    try file.setMenuBar(at: address, commandID: nil, tokens: tokens, application: nil)
  }
}

@Test func `Menu Bar rejects wildcard application targets`() throws {
  var file = try #require(menuSnapshot([]).file)
  #expect(throws: ConfigurationWriter.SaveError.invalidMenuBarPath) {
    try file.setMenuBar(
      at: address, commandID: nil, tokens: [.menuItem(name: "File"), .menuItem(name: "New")],
      application: .init(bundleIdentifier: "com.example.*", bundleName: "Invalid", path: "/Invalid.app"),
    )
  }
}

private func legacyEnvelope(_ command: Command.MenuBar) throws -> LegacyJSON {
  try LegacyJSON(String(data: JSONEncoder().encode(["menuBarCommand": command]), encoding: .utf8)!)
}

private func menuRow(_ command: Command.MenuBar, legacy: LegacyJSON? = nil) -> ConfigurationDocument.CommandRow {
  .init(
    id: "menu",
    name: "Saved Menu Bar",
    isEnabled: nil,
    kind: "menuBarCommand",
    content: .menuBar(command),
    legacyPayload: legacy,
  )
}

private func menuSnapshot(
  _ rows: [ConfigurationDocument.CommandRow],
  assigned: Bool = false,
) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: rows)
  if assigned {
    workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
    workflow.applicationActivationBundleID = target.bundleIdentifier
  }
  let group = ConfigurationDocument.Group(
    id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: "config", name: "Config", groups: [group])], requiresActivationReview: false,
  )
  return try ConfigurationReader.parse(file.encoded())
}
