import Carbon
@testable import Configuration
import Foundation
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct FreshImportServiceTests {
  @Test func `only paired rollout on a missing default location advertises first import`() throws {
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: URL(filePath: "/fixture"))
    let override = try ConfigurationLocation.resolve(in: ["--configuration", location.url.path])
    #expect(ServiceDelegate.triggerOnlyImportDigest(at: location, state: .missing, rolloutEnabled: true) ==
      location.snapshotDigest(for: Data()))
    #expect(ServiceDelegate.triggerOnlyImportDigest(at: nil, state: .missing, rolloutEnabled: true) == nil)
    #expect(ServiceDelegate.triggerOnlyImportDigest(at: override, state: .missing, rolloutEnabled: true) == nil)
    #expect(ServiceDelegate.triggerOnlyImportDigest(at: location, state: .missing, rolloutEnabled: false) == nil)
    for state in [ServiceIPC.Status.Configuration.loading, .loaded, .reloadError] {
      #expect(ServiceDelegate.triggerOnlyImportDigest(at: location, state: state, rolloutEnabled: true) == nil)
    }
  }

  @Test func `fresh activation permits matching triggers but no workflow ID or manual replay`() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: root)
    try location.prepareForObservation()
    let v3 = root.appending(path: "v3.json")
    try Self.archive.write(to: v3, options: .withoutOverwriting)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: v3)
    let pending = try await ConfigurationWriter.importNative(draft, at: location, verifyReader: { _ in }).document
    let application = RepeatTestApplication()
    application.bundle = "org.example.Target"
    var effects = [String]()
    let runner = ServiceRunner(
      frontmostApplication: { application }, hasAccessibility: { true }, canPost: { true }, secureInput: { false },
      recordAction: { effects.append($0.diagnosticName) }, openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(pending)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("focus") }

    let approval = try await ConfigurationWriter.prepareActivationApproval(in: pending)
    try ConfigurationWriter.save(approval, at: location)
    let typed = try await ConfigurationWriter.prepareEdit(in: approval.document) { file in
      try file.editWorkflow(at: Self.openAddress) {
        $0.keyboardActivation = .init(keyCode: UInt16(kVK_ANSI_P), modifiers: [.control])
        $0.commands = [
          .init(id: "notice", name: "Open Notification", isEnabled: true, kind: nil,
                content: .openNotification(.init(id: "notice"))),
        ]
      }
      var repeatRow = ConfigurationDocument.Workflow(id: "repeat", name: "Repeat", isEnabled: true, commands: [
        .init(id: "again", name: "Repeat", isEnabled: true, kind: "repeatLastWorkflow",
              content: .repeatLastWorkflow(.init(id: "again", name: "Repeat"))),
      ])
      repeatRow.keyboardActivation = .init(keyCode: UInt16(kVK_ANSI_R), modifiers: [.control])
      try file.appendWorkflow(repeatRow, at: .init(configurationID: "config", groupID: "group", workflowID: "repeat"),
                              createConfiguration: false, createGroup: false)
    }
    try ConfigurationWriter.save(typed, at: location)
    let fixture = try ConfigurationReader.load(from: location.url)
    runner.loadConfiguration(fixture)
    await assertDirectDenied(runner, fixture: fixture, location: location)
    try await assertApplicationDispatch(runner, application: application)
    try await assertKeyboardDelivery(runner, document: fixture, application: application)
    #expect(effects == ["focus.moveFocusToNextWindowGlobal", "openNotification", "openNotification"])

    // The old writer has no marker. The new reader must still preserve established native semantics.
    var markerFree = try #require(fixture.file)
    try markerFree.editWorkflow(at: Self.openAddress) { $0.requiresTriggerForRun = nil }
    runner.loadConfiguration(try ConfigurationReader.parse(markerFree.encoded()))
    #expect(try await runner.run("open") == .succeeded)
  }

  private func assertDirectDenied(
    _ runner: ServiceRunner, fixture: ConfigurationDocument, location: ConfigurationLocation,
  ) async {
    for id in ["focus", "open"] {
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(id) }
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(id, cliLocation: location) }
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run(id, editorSnapshot: (location, location.snapshotDigest(for: fixture.source)))
      }
    }
  }

  private func assertApplicationDispatch(_ runner: ServiceRunner, application: RepeatTestApplication) async throws {
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("focus",
                           origin: .applicationTrigger(bundleIdentifier: "org.example.Other", context: "frontMost"))
    }
    #expect(try await runner.run(
      "focus", origin: .applicationTrigger(bundleIdentifier: application.bundle, context: "frontMost"),
      activationIsCurrent: { true },
    ) == .succeeded)
  }

  private func assertKeyboardDelivery(
    _ runner: ServiceRunner, document: ConfigurationDocument, application: RepeatTestApplication,
  ) async throws {
    let keyboard = KeyboardActivation(
      frontmost: { application }, canPost: { true }, hasAccess: { true }, secureInput: { false },
    )
    keyboard.sessionActive = { true }
    keyboard.makeBindingTap = { configuration in
      { signature, handler, disruption in
        .init(
          configuration: configuration, syntheticSignature: signature, handler: handler, onDisruption: disruption,
          operations: .init(start: { _, _, context in context }, stop: { _, _, _ in }),
        )
      }
    }
    defer { keyboard.stop() }
    var outcomes = [ServiceIPC.RunOutcome]()
    keyboard.replace(
      from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { id, pid in
        do {
          let outcome = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
          outcomes.append(outcome)
        } catch { Issue.record(error) }
      },
    )
    try sendChord(kVK_ANSI_P, to: keyboard)
    await waitForRun { outcomes.count == 1 }
    try #require(runner.repeatHistory.workflowID == "open")
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("repeat") }
    try sendChord(kVK_ANSI_R, to: keyboard)
    await waitForRun { outcomes.count == 2 }
    #expect(outcomes == [.succeeded, .succeeded])
  }

  private func waitForRun(_ finished: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(1)
    while !finished(), ContinuousClock.now < deadline { await Task.yield() }
  }

  private func sendChord(_ code: Int, to keyboard: KeyboardActivation) throws {
    for down in [true, false] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: down))
      event.flags = [.maskNonCoalesced, .maskControl]
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(keyboard.handle(.init(
        id: UUID(), event: event, eventSource: nil, type: event.type, keyCode: Int64(code), isRepeat: false, proxy: nil,
      ), remap: { _ in true }))
    }
  }

  private nonisolated static let openAddress = ConfigurationWriter.WorkflowAddress(
    configurationID: "config", groupID: "group", workflowID: "open",
  )

  private static let archive = Data(#"""
  [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"focus","name":"Focus","trigger":{"application":[{"id":"target","application":{
      "bundleIdentifier":"org.example.Target","bundleName":"Target","path":"/Applications/Target.app"},
      "contexts":["frontMost"]}]},
      "commands":[{"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal",
        "meta":{"id":"focus-command","name":"Focus","enabled":true}}}]},
    {"id":"open","name":"Notification","commands":[{"openCommand":{"path":"https://example.invalid/fixture",
      "meta":{"id":"open-command","name":"Open","enabled":true}}}]}
  ]}]}]
  """#.utf8)
}
