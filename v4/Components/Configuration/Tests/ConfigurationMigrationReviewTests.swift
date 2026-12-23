import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationMigrationReviewTests {
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")

  private func registration(_ path: String) -> GuardedApplicationLaunch.Registration {
    let url = URL(filePath: path, directoryHint: .isDirectory)
    return .init(
      url: url,
      info: ["CFBundleIdentifier": "example.fixture"],
      executable: url.appendingPathComponent("Contents/MacOS/Fixture"),
    )
  }

  @Test(arguments: [false, true], [false, true])
  func `migration requires the exact registered destination at review and acceptance`(
    openURL: Bool,
    enabled: Bool,
  ) throws {
    let app = Command.Application(
      id: "app",
      application: .init(bundleIdentifier: "example.fixture", bundleName: "Fixture", path: "/Applications/Fixture.app"),
    )
    let row = ConfigurationDocument.CommandRow(
      id: "app", name: "App", isEnabled: enabled, kind: openURL ? "openCommand" : "applicationCommand",
      content: openURL ? .open(.init(application: app.application, path: "https://example.invalid", meta: app.meta)) :
        .application(app),
      legacyPayload: LegacyJSON("{}"),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    let exact = registration(app.application.path)
    #expect(throws: ConfigurationFile.MigrationReviewError.commandNotReviewable) {
      try file.setMigrationReview(at: address, commandID: "app", status: .verified)
    }
    try file.setMigrationReview(at: address, commandID: "app", status: .verified, registrations: { _ in [exact] })
    let draft = try ConfigurationWriter.LegacyImport(
      document: ConfigurationReader.parse(file.encoded()),
      sourceURL: URL(filePath: "fixture"),
      originalSource: file.encoded(),
    )
    for matches in [[], [exact, exact], [registration("/Applications/Moved.app")]] {
      #expect(!file.canReviewMigrationCommand(at: address, commandID: "app", registrations: { _ in matches }))
      #expect(try file.migrationReview(at: address, commandID: "app", registrations: { _ in matches }) == nil)
      #expect(throws: ConfigurationFile.MigrationReviewError.commandNotReviewable) {
        try ConfigurationWriter.updatingMigrationReview(
          draft,
          at: address,
          commandID: "app",
          status: .verified,
          accepted: true,
          registrations: { _ in matches },
        )
      }
    }
    #expect(try file.migrationReview(at: address, commandID: "app", registrations: { _ in
      [exact]
    })?.status == .verified)
    #expect(try file.encoded() == draft.document.source)
  }

  @Test func `reimport reports native-only configurations without changing workflows or settings`() throws {
    let shared = ConfigurationDocument.Configuration(id: "shared", name: "Shared", groups: [])
    let workflow = ConfigurationDocument.Workflow(
      id: "w", name: "Native workflow", isEnabled: false, commands: [], execution: "serial",
      keyboardActivation: .init(keyCode: 12, modifiers: [.command]),
    )
    let group = ConfigurationDocument.Group(
      id: "g", name: "Scoped", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
      rule: LegacyJSON(#"{"allowedBundleIdentifiers":["example.fixture"]}"#),
    )
    let local = ConfigurationDocument.Configuration(
      id: "local", name: "Local", groups: [group], preferredImportedKeyboardGroupIDs: ["g"],
      userModes: LegacyJSON("[]"),
    )
    let bytes = try ConfigurationFile(configurations: [shared, local]).encoded()
    let native = try ConfigurationReader.parse(bytes)
    let incoming = try ConfigurationReader.parse(ConfigurationFile(configurations: [shared]).encoded())

    let changes = ConfigurationWriter.migrationConflicts(native: native, incoming: incoming)
    #expect(changes.map(\.location) == ["Local"])
    #expect(changes.first?.change == "Configuration absent from incoming file; keep native by default.")
    #expect(try native.file?.encoded() == bytes)
    #expect(incoming.configurations.map(\.id) == ["shared"])
  }

  @Test func `reimport preserves ownership and execution order as separate differences`() throws {
    func document(reversed: Bool) throws -> ConfigurationDocument {
      let ids = reversed ? ["two", "one"] : ["one", "two"]
      let commands = ids.map { ConfigurationDocument.CommandRow(
        id: $0,
        name: $0,
        isEnabled: true,
        kind: nil,
        content: .unsupported,
      ) }
      let workflows = ids.map { ConfigurationDocument.Workflow(id: $0, name: $0, isEnabled: true, commands: commands) }
      let groups = ids.map { ConfigurationDocument.Group(
        id: $0,
        name: $0,
        symbol: "folder",
        color: "#000",
        isEnabled: true,
        workflows: workflows,
      ) }
      let file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: groups)])
      return try ConfigurationReader.parse(file.encoded())
    }
    let changes = try ConfigurationWriter.migrationConflicts(
      native: document(reversed: false),
      incoming: document(reversed: true),
    )
    let fields = changes.flatMap(\.differences).map(\.field)
    #expect(fields.count == 7)
    #expect(Set(fields) == ["groupOrder", "workflowOrder", "commandOrder"])
  }

  @Test func `reimport reports scope activation timing and enabled changes without command edits`() throws {
    func document(enabled: Bool) throws -> ConfigurationDocument {
      var workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: enabled, commands: [])
      workflow.trigger = LegacyJSON(enabled ? #"{"key":"a"}"# : #"{"key":"b"}"#)
      workflow.keyboardActivation = .init(keyCode: enabled ? 1 : 2, modifiers: [.command])
      workflow.execution = enabled ? "serial" : "concurrent"
      var group = ConfigurationDocument.Group(
        id: "g",
        name: "Group",
        symbol: "folder",
        color: "#000",
        isEnabled: enabled,
        workflows: [workflow],
      )
      group.rule = LegacyJSON(enabled ? #"{"allowedBundleIdentifiers":["example.fixture"]}"# : "{}")
      group.userModes = enabled ? LegacyJSON(#"[{"id":"mode"}]"#) : nil
      let file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
      return try ConfigurationReader.parse(file.encoded())
    }
    let native = try document(enabled: true)
    let incoming = try document(enabled: false)
    let changes = ConfigurationWriter.migrationConflicts(native: native, incoming: incoming)
    #expect(changes.map(\.location) == ["Config › Group", "Config › Group › Workflow"])
    #expect(changes.first?.differences.map(\.field) == ["isEnabled", "rule", "userModes"])
    #expect(changes.last?.differences.map(\.field) == [
      "execution",
      "isEnabled",
      "keyboardActivation.keyCode",
      "trigger",
    ])
    #expect(changes.first?.differences.first?.native == "true")
    #expect(changes.first?.differences.first?.incoming == "false")
    #expect(ConfigurationWriter.migrationConflicts(native: native, incoming: native).isEmpty)
  }

  private var mixedImport: Data { Data(#"""
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","workflows":[{"id":"w","name":"Workflow","commands":[
    {"systemCommand":{"kind":"minimizeAllOpenWindows","meta":{"id":"focus","name":"Minimize","enabled":true}}},
    {"futureCommand":{"meta":{"id":"future","name":"Unknown","enabled":true}}}
  ]}]}]}]
  """#.utf8)
  }

  @Test func `accepting one imported command preserves an inactive unresolved sibling and the source file`(
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let source = home.appending(path: "legacy.json")
    let bytes = mixedImport
    try bytes.write(to: source)
    let draft = try await historicalReview(from: source)
    #expect(throws: ConfigurationFile.MigrationReviewError.acceptanceRequiresVerification) {
      try ConfigurationWriter.updatingMigrationReview(
        draft,
        at: address,
        commandID: "focus",
        status: .unresolved,
        accepted: true,
      )
    }
    #expect(throws: ConfigurationFile.MigrationReviewError.acceptanceRequiresVerification) {
      try ConfigurationWriter.updatingMigrationReview(
        draft,
        at: address,
        commandID: "focus",
        status: .verified,
        accepted: true,
      )
    }
    let verified = try ConfigurationWriter.updatingMigrationReview(
      draft,
      at: address,
      commandID: "focus",
      status: .verified,
    )
    #expect(verified.originalSource == bytes)
    #expect(try verified.document.file?.migrationReview(at: address, commandID: "focus")?.accepted == false)
    let accepted = try ConfigurationWriter.updatingMigrationReview(
      verified,
      at: address,
      commandID: "focus",
      status: .verified,
      accepted: true,
    )
    let saved = try ConfigurationWriter.saveImport(accepted, at: location)
    let file = try #require(saved.file)
    #expect(try file.migrationReview(at: address, commandID: "focus")?.accepted == true)
    let workflow = try file.workflow(at: address)
    #expect(workflow.commands.count == 2 && workflow.commands.last?.migrationReview == nil)
    #expect(workflow.commands.last?.legacyPayload?.source.contains("futureCommand") == true)
    #expect(!workflow.executionSupport.isRunnable && file.requiresActivationReview)
    #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)
    #expect(try Data(contentsOf: source) == bytes)
  }

  private func historicalReview(from source: URL) async throws -> ConfigurationWriter.LegacyImport {
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: source)
    var historical = try #require(imported.document.file)
    historical.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(#"""
    {"systemCommand":{"kind":"minimizeAllOpenWindows","meta":{"id":"focus","name":"Minimize","enabled":true}}}
    """#)
    return try .init(
      document: ConfigurationReader.parse(historical.encoded()), sourceURL: imported.sourceURL,
      originalSource: imported.originalSource,
    )
  }
}
