import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationNewShellTests {
  private static let address = EditorFixture.target

  @MainActor @Test(arguments: [true, false])
  func `appended inline shell can be reviewed on existing ordinary and shell-only shortcuts`(
    appShortcut: Bool,
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let sourceURL = home.appending(path: "legacy.json")
    let command = appShortcut ? #"""
    {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.Terminal",
    "bundleName":"Terminal","displayName":"Terminal","path":"/System/Applications/Utilities/Terminal.app"},
    "meta":{"id":"previous","name":"Open Terminal","enabled":true}}}
    """# : #"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf original"}},
    "meta":{"id":"previous","name":"Original","enabled":true}}}
    """#
    let source = #"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"target","name":"Workflow","execution":"serial",
       "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"j","modifiers":["fn"]}]}},
       "commands":[\#(command)]}
    ]}]}]
    """#
    try Data(source.utf8).write(to: sourceURL)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: sourceURL)
    let saved = try ConfigurationWriter.saveImport(imported, at: location, approveAll: true)
    let original = try #require(try saved.file?.workflow(at: Self.address).importedKeyboardRoute ?? (
      appShortcut ? nil : InlineShellApproval.keyboardReview(
        in: saved, at: location, workflow: Self.address, commandID: "previous",
      )?.binding
    ))
    let removed = try await ConfigurationWriter.prepareEdit(in: saved) {
      try $0.removeCommand("previous", at: Self.address)
    }
    try ConfigurationWriter.save(removed, at: location)
    let sourceText = "printf example"
    let appended = try await ConfigurationWriter.prepareEdit(in: removed.document) {
      try $0.appendInlineShell(sourceText, at: Self.address)
    }
    try ConfigurationWriter.save(appended, at: location)
    let reopened = try ConfigurationReader.load(from: location.url)
    let row = try #require(try reopened.file?.workflow(at: Self.address).commands.first)
    #expect(reopened.file?.requiresActivationReview == true && row.legacyPayload == nil && row.id != "previous")
    #expect(InlineShellApproval.keyboardReview(
      in: reopened, at: location, workflow: Self.address, commandID: row.id,
    ) == nil)

    let preview = try await ConfigurationWriter.prepareActivationApproval(in: reopened).document
    let keyboard = try #require(InlineShellApproval.keyboardReview(
      in: preview, at: location, workflow: Self.address, commandID: row.id,
    ))
    #expect(keyboard.source == sourceText && keyboard.binding?.keys == original.keys)
    try await verifySeparateConsent(for: keyboard, in: preview, at: location, address: Self.address)
  }

  @MainActor @Test func `new inline shell can be reviewed on a retained imported shortcut`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let sourceURL = home.appending(path: "legacy.json")
    let source = #"""
    [{"id":"config","name":"Configuration","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"workflow","name":"Focus Left","execution":"serial",
       "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"h","modifiers":["fn"]}]}},
       "commands":[{"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal",
        "meta":{"id":"focus","name":"Focus Left","enabled":true}}}]}
    ]}]}]
    """#
    try Data(source.utf8).write(to: sourceURL)
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: sourceURL)
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: "config", groupID: "group", workflowID: "workflow",
    )
    let original = try #require(try imported.document.file?.workflow(at: address))
    let sourceText = "#!/bin/sh\nprintf focus"
    let staged = try await ConfigurationWriter.prepareEdit(in: imported.document) {
      try $0.replaceWindowFocusWithInlineShell(sourceText, commandID: "focus", at: address)
    }
    #expect(staged.document.file?.requiresActivationReview == true)
    #expect(InlineShellApproval.keyboardReview(
      in: staged.document, at: location, workflow: address, commandID: "focus",
    ) == nil)
    let preview = try await ConfigurationWriter.prepareActivationApproval(in: staged.document).document
    let workflow = try #require(try preview.file?.workflow(at: address))
    let row = try #require(workflow.commands.first)
    #expect(row.id == "focus")
    #expect(row.legacyPayload == nil)
    #expect(workflow.importedKeyboardRoute == original.importedKeyboardRoute)
    let keyboard = try #require(InlineShellApproval.keyboardReview(
      in: preview, at: location, workflow: address, commandID: row.id,
    ))
    #expect(keyboard.source == sourceText)
    #expect(keyboard.binding?.keys == original.importedKeyboardRoute?.keys)

    var forgedFile = try #require(preview.file)
    try forgedFile.editWorkflow(at: address) { $0.commands[0].keyboardScriptDigest = Data([0]) }
    let forged = try ConfigurationReader.parse(forgedFile.encoded())
    #expect(InlineShellApproval.keyboardReview(
      in: forged, at: location, workflow: address, commandID: row.id,
    ) == nil)
    try await verifySeparateConsent(for: keyboard, in: preview, at: location, address: address)
  }

  @MainActor private func verifySeparateConsent(
    for keyboard: InlineShellApproval.Review, in document: ConfigurationDocument, at location: ConfigurationLocation,
    address: ConfigurationWriter.WorkflowAddress,
  ) async throws {
    try document.source.write(to: location.url, options: .atomic)
    let commandID = keyboard.commandID
    let manual = try #require(InlineShellApproval.review(
      in: document, at: location, workflow: address, commandID: commandID,
    ))
    try InlineShellApproval.approve(manual, at: location)
    #expect(InlineShellApproval.approvedSource(for: manual, at: location) == manual.source)
    #expect(InlineShellApproval.approvedSource(for: keyboard, at: location) == nil)
    try InlineShellApproval.approve(keyboard, at: location)
    #expect(InlineShellApproval.approvedSource(for: keyboard, at: location) == keyboard.source)

    let changed = try await ConfigurationWriter.prepareEdit(in: document) {
      try $0.setLiteralInlineShellSource("printf changed", commandID: commandID, at: address)
    }.document
    try changed.source.write(to: location.url, options: .atomic)
    let changedManual = try #require(InlineShellApproval.review(
      in: changed, at: location, workflow: address, commandID: commandID,
    ))
    let changedKeyboard = try #require(InlineShellApproval.keyboardReview(
      in: changed, at: location, workflow: address, commandID: commandID,
    ))
    #expect(InlineShellApproval.approvedSource(for: changedManual, at: location) == nil)
    #expect(InlineShellApproval.approvedSource(for: changedKeyboard, at: location) == nil)
  }

  @Test func `executable paths stay one literal argument and never become shell text`() throws {
    var file = try #require(try EditorFixture.snapshot(commands: []).file)
    #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try file.appendShell("relative", executable: true, at: Self.address)
    }
    let path = "/fixture/file with spaces; echo"
    try file.appendShell(path, executable: true, at: Self.address)
    let row = try file.workflow(at: Self.address).commands[0]
    #expect(row.nativeShell?.source == .path(path) && row.nativeShell?.shellExecution == .executable)
    #expect(row.keyboardScriptDigest == nil && file.requiresActivationReview)
    let review = InlineShellApproval.reviewedSource(row, single: true, keyboard: false)
    #expect(review?.executableShellArguments == [path])
    try file.setLiteralInlineShellSource("/fixture/new", commandID: row.id, at: Self.address)
    let edited = try file.workflow(at: Self.address).commands[0]
    #expect(edited.nativeShell?.source == .path("/fixture/new"))
    #expect(edited.inlineShellRevision != row.inlineShellRevision)
  }

  @Test func `Inline shell persists as a fresh unapproved command`() async throws {
    let original = try EditorFixture.snapshot(commands: [])
    let edit = try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.appendInlineShell("echo hello", at: Self.address)
    }
    let file = try #require(edit.document.file)
    let row = try #require(file.workflow(at: Self.address).commands.last)
    let script = try #require(row.editableLiteralInlineShell)

    #expect(row.id == script.command.meta.id && UUID(uuidString: row.id) != nil)
    #expect(row.name == "Inline Shell Script" && row.isEnabled == true)
    #expect(row.legacyPayload == nil)
    #expect(row.inlineShellRevision != nil)
    #expect(script.source == "echo hello")
    #expect(file.requiresActivationReview)

    let data = try file.encoded()
    let persisted = try #require(ConfigurationReader.parse(data).file)
    let savedRow = try #require(persisted.workflow(at: Self.address).commands.last)
    #expect(savedRow.editableLiteralInlineShell?.source == "echo hello")
    #expect(savedRow.inlineShellRevision == row.inlineShellRevision)
    #expect(persisted.requiresActivationReview)
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    let review = try #require(InlineShellApproval.review(
      in: edit.document, at: location, workflow: Self.address, commandID: row.id,
    ))
    #expect(InlineShellApproval.approvedSource(for: review, at: location) == nil)
    let changed = try await ConfigurationWriter.prepareEdit(in: edit.document) {
      try $0.setLiteralInlineShellSource("echo changed", commandID: row.id, at: Self.address)
    }
    let updated = try #require(changed.document.file?.workflow(at: Self.address).commands.last)
    #expect(updated.inlineShellRevision != row.inlineShellRevision)
    #expect(updated.id == row.id)
  }

  @Test func `Inline shell rejects invalid source`() async throws {
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedSource) {
      try await ConfigurationWriter.prepareEdit(in: EditorFixture.snapshot(commands: [])) {
        try $0.appendInlineShell(" \n", at: Self.address)
      }
    }
  }
}
