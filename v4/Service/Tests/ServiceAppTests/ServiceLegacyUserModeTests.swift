import Configuration
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing

private let legacyUserModesFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyUserModes.json")
  .standardizedFileURL

@Test func `User Mode workflow values use v3 status formatting`() {
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.enable, name: "Mode", isEnabled: true) == "Mode ✅")
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.disable, name: "Mode", isEnabled: false) == "Mode ⏸️")
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.toggle, name: "Mode", isEnabled: true) == "Mode: ✅")
  #expect(ServiceWorkflowValues.legacyUserModeOutput(.toggle, name: "Mode", isEnabled: false) == "Mode: ⏸️")
}

@MainActor
@Test func `approved manual User Mode commands preserve only surviving session modes`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyUserModesFixture).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  defer { runner.stop() }
  let first = LegacyUserModeState.Key(configurationID: "first", modeID: "shared")
  let second = LegacyUserModeState.Key(configurationID: "second", modeID: "shared")
  let other = LegacyUserModeState.Key(configurationID: "first", modeID: "other")

  runner.loadConfiguration(pending)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("enable") }
  runner.loadConfiguration(approved)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("enable", origin: .keyboardTrigger(processIdentifier: 1))
  }
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("enable", origin: .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"))
  }
  #expect(try await runner.run("disable") == .noOp)
  #expect(try await runner.run("enable") == .succeeded)
  #expect(try await runner.run("enable") == .noOp)
  #expect(runner.legacyUserModes.enabledModes == [first])
  #expect(try await runner.run("toggle") == .succeeded)
  #expect(try await runner.run("enable-second") == .succeeded)
  #expect(runner.legacyUserModes.enabledModes == [first, second, other])

  var file = try #require(approved.file)
  file.configurations[1].userModes = nil
  try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
  #expect(runner.legacyUserModes.enabledModes == [first, other])
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("enable-second") }
  #expect(try await runner.run("disable") == .succeeded)
  #expect(try await runner.run("toggle") == .succeeded)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)

  runner.loadConfiguration(approved)
  #expect(try await runner.run("enable-second") == .succeeded)
  runner.configurationReloadFailed = true
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await runner.run("enable-second") }
  runner.configurationReloadFailed = false // Same-snapshot recovery.
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  #expect(try await runner.run("enable-second") == .succeeded)
  runner.loadConfiguration(pending)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
  await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("enable-second") }
  runner.loadConfiguration(approved)
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
}

@MainActor
@Test func `mode-gated passthrough Escape is not promoted to an unconditional disable`() async throws {
  let mode = #"{"id":"m","name":"Mode","isEnabled":false}"#
  let source = """
  [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"global","name":"Global","workflows":[{"id":"enable","name":"Enable","commands":[
      {"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":\(mode)}},"meta":{"id":"on","name":"Enable","enabled":true}}}]}]},
    {"id":"conditional","name":"Conditional","userModes":[\(mode)],"rule":{"allowedBundleIdentifiers":["org.example.Player"]},
     "workflows":[{"id":"disable","name":"Disable","trigger":{"keyboardShortcuts":{"passthrough":true,"shortcuts":[{"key":"⎋"}]}},
       "commands":[{"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":\(mode)}},"meta":{"id":"off","name":"Disable","enabled":true}}}]}]}]}]
  """
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
  let file = try #require(approved.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  #expect(KeyboardActivation.importedSession(file: file, layout: layout) == nil)
  let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
  defer { runner.stop() }
  runner.loadConfiguration(approved)
  #expect(try await runner.run("enable") == .succeeded)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("disable", origin: .keyboardTrigger(processIdentifier: 1))
  }
  #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "m")])
}

@MainActor
@Test func `nested User Mode commands use the child owner and reject a reload during execution`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyUserModesFixture).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(approved.file)
  let dock = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"probe","name":"Probe","content":{"dock":{"_0":"showDesktop","metadata":{"id":"probe","name":"Probe","enabled":true}}}}
  """#.utf8))
  let call = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"call","name":"Call","content":{"runWorkflow":{"_0":{"workflowID":"enable-second","meta":{"id":"call","name":"Call","enabled":true}}}}}
  """#.utf8))
  file.configurations[0].groups[0].workflows[0].commands = [dock, call]
  let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
  file.configurations[0].groups[0].workflows[0].name = "New Revision"
  let reloaded = try ConfigurationReader.parse(JSONEncoder().encode(file))

  var duringProbe: (() -> Void)?
  let runner = ServiceRunner(runSavedSystemAction: { _ in
    duringProbe?()
    return .invoked
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(document)
  #expect(try await runner.run("enable") == .succeeded)
  #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "second", modeID: "shared")])
  runner.loadConfiguration(pending)
  runner.loadConfiguration(document)

  duringProbe = { [weak runner] in runner?.loadConfiguration(reloaded) }
  await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await runner.run("enable") }
  #expect(runner.legacyUserModes.enabledModes.isEmpty)
}
