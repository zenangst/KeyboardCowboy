import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationOpenAppCreationTests {
  private static let address = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "workflow",
  )
  private static let application = ApplicationCatalog.Application(
    bundleIdentifier: "com.example.App", bundleName: "Example", displayName: "Example App",
    path: "/Applications/Example.app",
  )

  @Test(arguments: [
    Set<Command.Application.Modifier>(), [.background], [.onlyIfNotRunning], [.background, .onlyIfNotRunning],
    [.background, .hidden, .waitForAppToLaunch], [.switchSpace], [.switchSpace, .onlyIfNotRunning, .waitForAppToLaunch],
  ])
  func `Open App appends a runnable saved command without changing existing rows`(
    modifiers: Set<Command.Application.Modifier>,
  ) async throws {
    let original = try Self.snapshot()
    let addition = try await Self.add(to: original, modifiers: modifiers)
    let file = try #require(addition.document.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.last)
    let command = try #require(row.editableOpenAppCommand)
    #expect(workflow.commands.count == 2)
    #expect(workflow.commands.first?.legacyPayload?
      .source == #"{"textCommand":{"future":[123456789012345678901234567890]}}"#)
    #expect(row.id == command.meta.id && UUID(uuidString: row.id) != nil)
    #expect(row.name == "Open App" && row.isEnabled == true && row.legacyPayload == nil)
    #expect(command.action == .open && command.application == Self.application && command.modifiers == modifiers)
    #expect(command.application.displayName == Self.application.displayName)
    #expect(!file.requiresActivationReview)
    guard case let .steps(steps) = file.executionSupport(for: workflow),
          case let .application(runtimeCommand) = steps.last
    else {
      Issue.record("Expected a saved Open App execution step")
      return
    }

    #expect(runtimeCommand.modifiers == modifiers)
  }

  @Test(arguments: [
    Set<Command.Application.Modifier>([.switchSpace, .background]), [.switchSpace, .hidden],
  ])
  func `Open App rejects incompatible launch options`(modifiers: Set<Command.Application.Modifier>) async throws {
    let original = try Self.snapshot()
    await #expect(throws: ConfigurationWriter.SaveError.invalidOpenAppModifiers) {
      try await Self.add(to: original, modifiers: modifiers)
    }
  }

  @Test func `Open App rejects an invalid application identifier`() async throws {
    let original = try Self.snapshot()
    await #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) {
      try await ConfigurationWriter.prepareEdit(in: original) {
        try $0.appendOpenApp(
          at: Self.address, application: .init(
            bundleIdentifier: "com.example.*",
            bundleName: "Invalid",
            path: "/Invalid.app",
          ),
          modifiers: [],
        )
      }
    }
  }

  @Test func `Open App requires revision-checked saving and approval for assigned workflows`() async throws {
    let original = try Self.snapshot(assigned: true)
    let originalFile = try #require(original.file)
    #expect(originalFile.keyboardActivations().isEmpty)
    let addition = try await Self.add(to: original, modifiers: [.onlyIfNotRunning])
    let pending = try #require(addition.document.file)
    #expect(pending.requiresActivationReview)
    #expect(pending.activationReview().keyboardActivations.map(\.workflowID) == [Self.address.workflowID])

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let external = original.source + Data("\n".utf8)
    try external.write(to: location.url)
    #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try ConfigurationWriter.save(addition, at: location)
    }
    #expect(try ConfigurationReader.read(from: location.url) == external)
    try original.source.write(to: location.url)
    try ConfigurationWriter.save(addition, at: location)
    let saved = try ConfigurationReader.load(from: location.url)
    #expect(saved.file?.requiresActivationReview == true)
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: saved)
    try ConfigurationWriter.save(approval, at: location)
    let approved = try #require(ConfigurationReader.load(from: location.url).file)
    #expect(!approved.requiresActivationReview)
    #expect(approved.keyboardActivations().map(\.workflowID) == [Self.address.workflowID])
  }

  private static func snapshot(assigned: Bool = false) throws -> ConfigurationDocument {
    let row = ConfigurationDocument.CommandRow(
      id: "opaque", name: "Disabled legacy command", isEnabled: false, kind: "textCommand", content: .unsupported,
      legacyPayload: LegacyJSON(#"{"textCommand":{"future":[123456789012345678901234567890]}}"#),
    )
    var workflow = ConfigurationDocument.Workflow(
      id: address.workflowID,
      name: "Workflow",
      isEnabled: true,
      commands: [row],
    )
    if assigned { workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control]) }
    let group = ConfigurationDocument.Group(
      id: address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
    )
    let file = ConfigurationFile(
      configurations: [.init(id: address.configurationID, name: "Config", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }

  private static func add(
    to snapshot: ConfigurationDocument, modifiers: Set<Command.Application.Modifier>,
  ) async throws -> ConfigurationWriter.Edit {
    try await ConfigurationWriter.prepareEdit(in: snapshot) {
      try $0.appendOpenApp(at: address, application: application, modifiers: modifiers)
    }
  }
}
