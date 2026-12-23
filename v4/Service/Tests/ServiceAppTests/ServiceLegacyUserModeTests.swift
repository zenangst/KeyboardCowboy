import AppKit
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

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
    try await runner.run(
      "enable",
      origin: .applicationTrigger(bundleIdentifier: "com.example.fixture", context: "activated"),
    )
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
@Test(arguments: [false, true])
func `a reviewed isolated keyboard pair owns input only in its session mode`(reactivate: Bool) async throws {
  let app = try injectedKeyboardTarget()
  let mode = #"{"id":"m","name":"Mode","isEnabled":true}"#
  let url = try writeModePair(mode: mode)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  var file = try #require(draft.file)
  #expect(!file.hasImportedKeyboardRoutes)
  try file.importOriginalKeyboardTriggers(in: "conditional", layout: layout)
  let reviewed = try await ConfigurationWriter
    .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
    .document
  file = try #require(reviewed.file)
  let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["pair"])
  #expect(route.requiredModeID == "m" && route.dispatchesRepeat == nil)
  let key = try #require(route.keys.first)
  try await verifyPair(app: app, reviewed: reviewed, key: key, reactivate: reactivate)
  if reactivate { return }
  // A mode cannot take over an existing unconditional root with a stale review.
  var collision = file
  collision.configurations[0].groups[0].workflows[0].trigger = file.configurations[0].groups[1].workflows[0].trigger
  #expect(collision.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
  file.configurations[0].userModes = nil
  #expect(file.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
}

@MainActor private func verifyPair(
  app: NSRunningApplication, reviewed: ConfigurationDocument,
  key: ConfigurationFile.ImportedKeyboardRoute.Key, reactivate: Bool,
) async throws {
  var posted: [String] = []
  let runner = pairRunner(app) { posted.append($0) }
  let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
  defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
  runner.loadConfiguration(reviewed)
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .noOp)
  var modes = runner.legacyUserModes
  var checks = 0
  var dispatches = 0
  let modeKey = LegacyUserModeState.Key(configurationID: "c", modeID: "m")
  keyboard.replace(
    from: reviewed,
    activeModeID: nil,
    pressPeek: { _, _ in nil },
    releasePeek: { _, _ in },
    run: { _, _ in Issue.record("Missing target") },
    runMatchedMenu: { id, target in
      dispatches += 1
      do { _ = try await runner.run(id, origin: origin, matchedApplication: target) } catch { Issue.record(error) }
    },
    modeActivation: { checks += 1; return modes.generation($0, enabled: $1) },
  )
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
  event.flags = .init(rawValue: key.flags)
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  for enabled in [false, true] {
    if enabled { #expect(try await runner.run("enable") == .succeeded) }
    modes = runner.legacyUserModes
    deliverPair(event, tap: tap, enabled: enabled)
  }
  let deadline = ContinuousClock.now + .seconds(1)
  if reactivate {
    let before = checks
    _ = try modes.apply(.disable, to: modeKey)
    _ = try modes.apply(.enable, to: modeKey)
    while checks == before, ContinuousClock.now < deadline { await Task.yield() }
    #expect(checks > before && dispatches == 0 && posted.isEmpty)
    return
  }
  while posted.count < 2, ContinuousClock.now < deadline { await Task.yield() }
  #expect(posted == ["a", "b"])
}

@MainActor private func pairRunner(_ app: NSRunningApplication, record: @escaping (String) -> Void) -> ServiceRunner {
  ServiceRunner(
    frontmostApplication: { app },
    hasAccessibility: { true },
    canPost: { true },
    postKeyboardSequence: { command, _, target in
      #expect(target == app)
      record(command.meta.id)
      return true
    },
    openEditor: { Issue.record("Unexpected editor") },
  )
}

@MainActor private func deliverPair(_ event: CGEvent, tap: MachPortSystem.EventTap.Context, enabled: Bool) {
  for (type, repeating) in [(CGEventType.keyDown, 0), (.keyDown, 1), (.keyUp, 0)] {
    event.type = type
    event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(repeating))
    #expect((tap.deliver(type: type, event: event) == nil) == enabled)
  }
}

@MainActor private func writeModePair(
  mode: String,
) throws -> URL {
  let source = """
  [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"controls","name":"Controls","workflows":[{"id":"enable","name":"Enable","commands":[
      {"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":\(mode)}},"meta":{"id":"on","name":"Enable",\
  "enabled":true}}}]}]},
    {"id":"conditional","name":"Conditional","userModes":[\(mode)],"workflows":[
      {"id":"pair","name":"Keys","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\
  "shortcuts":[{"key":"g","modifiers":["fn"]}]}},
       "commands":[
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\
  "modifiers":["@"]}]}}},"meta":{"id":"a","name":"First","enabled":true}}},
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"b",\
  "modifiers":["@"]}]}}},"meta":{"id":"b","name":"Second","enabled":true}}}
       ]}]}]}]
  """
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  return url
}

@MainActor
@Test func `nested User Mode commands use the child owner and reject a reload during execution`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyUserModesFixture).document
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(approved.file)
  let dock = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"probe","name":"Probe","content":{"dock":{"_0":"showDesktop","metadata":{"id":"probe","name":"Probe",\#
  "enabled":true}}}}
  """#.utf8))
  let call = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(#"""
  {"id":"call","name":"Call","content":{"runWorkflow":{"_0":{"workflowID":"enable-second","meta":{"id":"call",\#
  "name":"Call","enabled":true}}}}}
  """#.utf8))
  file.configurations[0].groups[0].workflows[0].commands = [dock, call]
  let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
  file.configurations[0].groups[0].workflows[0].name = "New Revision"
  let reloaded = try ConfigurationReader.parse(JSONEncoder().encode(file))

  var duringProbe: (() -> Void)?
  let runner = ServiceRunner(runSavedSystemAction: { _, _ in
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
