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
private let targetApp = ApplicationCatalog.Application(
  bundleIdentifier: "com.example.viewer", bundleName: "Viewer", displayName: "Example Viewer", path: "/Viewer.app",
)
private let opaque = ConfigurationDocument.CommandRow(
  id: "opaque", name: "Opaque", isEnabled: false, kind: "future", content: .unsupported,
  legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
)

@Test(arguments: ["https://example.com/a%20file?q=a%2Fb", "~/Documents/a file", "file:///tmp/a%20file"], [false, true])
func `appending Open preserves the literal destination and follows activation review`(
  path: String,
  assigned: Bool,
) async throws {
  let application = assigned ? targetApp : nil
  let original = try snapshot(assigned: assigned)
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setOpenCommand(at: address, commandID: nil, path: path, application: application)
  }

  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  #expect(workflow.commands.count == 2)
  let neighbor = try #require(workflow.commands.first)
  #expect(neighbor.id == opaque.id && neighbor.legacyPayload?.source == opaque.legacyPayload?.source)
  let row = try #require(workflow.commands.last)
  let command = try #require(row.editableOpenCommand)
  #expect(UUID(uuidString: row.id) != nil && row.id == command.meta.id)
  #expect(row.name == "Open" && row.name == command.meta.name && row.kind == "openCommand")
  #expect(row.isEnabled == true && command.meta.isEnabled && row.legacyPayload == nil)
  #expect(command.path == path && command.application == application && command.reuseBrowserTab == nil)
  #expect(command.application?.displayName == application?.displayName)
  #expect(file.requiresActivationReview == assigned)
  #expect(workflow.keyboardActivation?.keyCode == (assigned ? 12 : nil))
  #expect(workflow.keyboardActivation?.modifiers == (assigned ? [.control] : nil))
  let review = file.activationReview()
  #expect(review.runnableWorkflows.map(\.id) == [address.workflowID])
  #expect(review.keyboardActivations.isEmpty)
  guard case let .steps(steps) = file.executionSupport(for: workflow), steps.count == 1,
        case let .open(step) = steps[0]
  else {
    Issue.record("Expected one runnable Open step")
    return
  }

  #expect(step.path == path && step.application == application)
}

@Test(arguments: [
  "", "relative/path", "file://remote.example/path", "custom:value", "/tmp/a\0b", "$unknown", "$pasteboard",
  "${PASTEBOARD}", "$PASTEBOARD\0",
])
func `appending Open rejects invalid destinations`(path: String) async throws {
  let original = try snapshot()
  await #expect(throws: ConfigurationWriter.SaveError.invalidOpenDestination) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setOpenCommand(at: address, commandID: nil, path: path, application: nil)
    }
  }
}

@Test(arguments: Command.ContextVariable.allCases)
func `Open authors exact saved context variables`(variable: Command.ContextVariable) async throws {
  let original = try snapshot()
  let path = "$" + variable.rawValue
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setOpenCommand(at: address, commandID: nil, path: path, application: nil)
  }
  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.last)
  #expect(row.editableOpenCommand?.path == path)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == [address.workflowID])
  #expect(file.executionSupport(for: workflow).editorRunBlocker == .requiresExternalContext)
}

@Test func `appending Open rejects invalid application targets`() async throws {
  let original = try snapshot()
  let invalidTarget = ApplicationCatalog.Application(
    bundleIdentifier: "com.example.*",
    bundleName: "App",
    path: "/App.app",
  )
  await #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setOpenCommand(at: address, commandID: nil, path: "/tmp/file", application: invalidTarget)
    }
  }
}

@Test func `appending an Open command cannot overwrite a newer revision`() async throws {
  let original = try snapshot()
  let first = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setOpenCommand(at: address, commandID: nil, path: "https://example.com", application: nil)
  }
  let stale = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setOpenCommand(at: address, commandID: nil, path: "/tmp/file", application: targetApp)
  }
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)

  try ConfigurationWriter.save(first, at: location)
  #expect(throws: ConfigurationWriter.SaveError.conflict) { try ConfigurationWriter.save(stale, at: location) }
  #expect(try Data(contentsOf: location.url) == first.document.source)
}

private func snapshot(assigned: Bool = false) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: [opaque])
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
