import AppKit
import Carbon
import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
struct NativeWindowMigrationTests {
  private let bundleID = "org.example.WindowMigration.Finder"
  private let path = "/Fixtures/Finder.app"
  private let dailyFinder = "DA8A39CB-09E3-4E26-BD7F-DC1AA16DF30D"
  private let dailyOpen = "D9EEB169-AE88-40E9-BD6E-B348DF42AED6"
  private let dailyPrevious = "E4867E63-FF93-4694-BDE4-D806D978EEEF"

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_WINDOW_MIGRATION_SNAPSHOT"] != nil))
  func `daily candidate projects its window shortcuts without executing them`() async throws {
    let snapshot = try #require(ProcessInfo.processInfo.environment["KC_WINDOW_MIGRATION_SNAPSHOT"])
    let pending = try ConfigurationReader.load(from: URL(filePath: snapshot))
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let file = try #require(reviewed.file)
    #expect(pending.file?.requiresActivationReview == true)
    #expect(file.schemaVersion == ConfigurationFile.nativeVersion)
    #expect(!file.requiresActivationReview)

    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes[dailyFinder]?.keys.map(\.code) == [UInt16(kVK_ANSI_N)])
    #expect(routes[dailyOpen]?.keys.map(\.code) == [UInt16(kVK_ANSI_E)])
    #expect(routes[dailyPrevious]?.keys.map(\.code) == [UInt16(kVK_ANSI_Comma)])
    try checkDailyExecutableRoutes(file, layout: layout)
    try await checkDailyWindowActions(pending: pending, reviewed: reviewed)
  }

  private func checkDailyExecutableRoutes(
    _ file: ConfigurationFile, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) throws {
    let expected = [
      ("8F671713-21CB-4A69-9E71-D51FC75B613F", kVK_ANSI_H),
      ("5D478388-9096-424A-BC39-94358A4A807D", kVK_ANSI_J),
      ("41AA81C4-223B-45BB-8D68-2DF69CDA7007", kVK_ANSI_K),
      ("F0C41F47-4C8E-46DB-AA44-ED274E94E06E", kVK_ANSI_L),
    ]
    let routes = file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    for (id, code) in expected {
      let workflow = try file.workflowForRun(id)
      let row = try #require(workflow.commands.first)
      try #require(workflow.commands.count == 1 && row.isEffectivelyEnabled)
      guard case let .script(script) = row.content else {
        Issue.record("Expected an executable script row")
        continue
      }

      #expect(script.shellExecution == .executable)
      #expect(workflow.importedKeyboardRoute?.keys.map(\.code) == [UInt16(code)])
      #expect(routes[id]?.keys.map(\.code) == [UInt16(code)])
      #expect(routes[id]?.guardedPrecedingKeys?.contains { $0.code == UInt16(kVK_ANSI_W) } == true)
    }
  }

  private func checkDailyWindowActions(pending: ConfigurationDocument, reviewed: ConfigurationDocument) async throws {
    let finderPath = "/System/Library/CoreServices/Finder.app"
    let host = ModeLaunchHost.installedFixture("com.apple.finder", path: finderPath)
    let app = RepeatTestApplication()
    var actions: [ServiceRunner.Action] = []
    let runner = ServiceRunner(
      frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true },
      modeHost: host, recordAction: { actions.append($0) }, openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(pending)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await runner.run(dailyFinder, origin: origin)
    }
    #expect(actions.isEmpty)
    runner.loadConfiguration(reviewed)
    for id in [dailyFinder, dailyOpen, dailyPrevious] {
      #expect(try await runner.run(id, origin: origin) == .succeeded)
    }
    try #require(actions.count == 3)
    guard case let .savedApplicationOpen(finder, _) = actions[0],
          case let .application(.open, rex, modifiers) = actions[1],
          case .lastFocusedWindow(acrossSpaces: true) = actions[2] else {
      Issue.record("Unexpected window actions for the daily shortcuts")
      return
    }

    #expect(finder.application.path == finderPath && finder.modifiers == [.switchSpace])
    #expect(rex == "com.superlogical.rex" && modifiers == [.switchSpace])
    let step = ServiceRunner.Dispatcher.Step(metadata: .init(id: "open"), payload: actions[1])
    #expect([step].isStandaloneApplicationOpen)
  }

  @Test func `native publication retains window navigation and standalone dispatch`() async throws {
    let open = row("open", .navigation(.openAppInSpace(bundleID: bundleID), metadata: .init(id: "open")))
    let previous = row("previous", .navigation(.lastFocusedWindow(acrossSpaces: true), metadata: .init(id: "previous")))
    let source = file([open, previous])
    let projection = try await publish(source)
    var actions: [ServiceRunner.Action] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, hasAccessibility: { true }, canPost: { true },
                               recordAction: { actions.append($0) },
                               openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(projection.pending)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run("open") }
    #expect(actions.isEmpty)

    runner.loadConfiguration(projection.reviewed)
    #expect(try await runner.run("open") == .succeeded)
    #expect(try await runner.run("previous") == .succeeded)
    try #require(actions.count == 2)
    guard case let .application(.open, id, modifiers) = actions[0],
          case .lastFocusedWindow(acrossSpaces: true) = actions[1] else {
      Issue.record("Native window commands did not reach their expected Service actions")
      return
    }

    #expect(id == bundleID)
    #expect(modifiers == [.switchSpace])
    let step = ServiceRunner.Dispatcher.Step(metadata: .init(id: "open"), payload: actions[0])
    #expect([step].isStandaloneApplicationOpen)
  }

  @Test func `native publication retains explicit Finder identity but blocks pathless Open`() async throws {
    let explicit = row("explicit", .application(.init(
      id: "explicit", application: .init(bundleIdentifier: bundleID, bundleName: "Finder", path: path),
    )))
    let pathless = row("pathless", .application(.init(
      id: "pathless", application: .init(bundleIdentifier: bundleID, bundleName: "Finder", path: ""),
    )))
    let source = file([explicit, pathless])
    let projection = try await publish(source)
    let stored = try #require(projection.reviewed.file)
    let explicitRow = try #require(stored.workflowForRun("explicit").commands.first)
    guard case let .application(command) = explicitRow.content else {
      Issue.record("Native publication did not retain the saved application")
      return
    }

    #expect(command.application.path == path)
    let wrapper = URL(filePath: path, directoryHint: .isDirectory)
    let binary = wrapper.appending(path: "Contents/MacOS/Finder")
    let kernelPinned = GuardedApplicationLaunch.Process(
      pid: 42, launched: .distantPast, identifier: bundleID, wrapper: wrapper, executable: binary,
    )
    var host = ModeLaunchHost.installedFixture(bundleID, path: path)
    host.registrations = { _ in [.init(url: wrapper, info: ["CFBundleIdentifier": bundleID], executable: binary)] }
    host.running = { _ in nil }
    host.savedOpenRunning = { _ in [kernelPinned] }
    #expect(host.savedOpenInventory.matchesSavedApplication(command, candidate: kernelPinned))
    #expect(!host.applicationInventory.matchesSavedApplication(command, candidate: kernelPinned))
    var opened: [String] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, modeHost: host, openSavedApplication: { command in
      opened.append(command.application.path)
      return true
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(source.encoded()))
    #expect(try await runner.run("pathless") == .succeeded)
    #expect(opened == [path])
    opened.removeAll()

    runner.loadConfiguration(projection.reviewed)
    #expect(try await runner.run("explicit") == .succeeded)
    let nativePathless = try stored.workflowForRun("pathless")
    #expect(nativePathless.commands.first?.id == "pathless")
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("pathless") }
    #expect(opened == [path])
  }

  @Test func `native executable dispatch requires activation review and a keyboard receipt`() async throws {
    var fixture = try await ImportedExecutableDispatchTests.Fixture(chords: [("l", kVK_ANSI_L)], scenario: .plain)
    defer { fixture.remove() }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let publication = try await ConfigurationWriter.NativePublication(upgrading: fixture.location.url, layout: layout)
    let pending = publication.document
    let reviewed = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let keyboard = fixture.keyboard()
    defer { keyboard.stop() }
    for document in [pending, reviewed] {
      try document.source.write(to: fixture.location.url, options: .atomic)
      keyboard.replace(
        from: document, activeModeID: nil, shellLocation: fixture.location, canRunShell: { true },
        runShell: { _, _, _, _ in Issue.record("Unexpected shell dispatch") },
        pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
      )
      #expect(keyboard.importedExecutableIDs.isEmpty)
      #expect(keyboard.shellReviews.isEmpty)
    }
    fixture.document = reviewed
    let receipt = try #require(fixture.approve()["l"])
    let runner = fixture.runner()
    defer { runner.stop() }
    runner.loadConfiguration(pending)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await fixture.run("l", on: runner, review: receipt, app: fixture.app)
    }
    #expect(fixture.recorder.effects.isEmpty)
  }

  private func row(
    _ id: String, _ content: ConfigurationDocument.CommandRow.Content,
  ) -> ConfigurationDocument.Workflow {
    .init(id: id, name: id, isEnabled: true, commands: [
      .init(id: id, name: id, isEnabled: true, kind: nil, content: content),
    ])
  }

  private func file(_ rows: [ConfigurationDocument.Workflow]) -> ConfigurationFile {
    let group = ConfigurationDocument.Group(
      id: "g", name: "Fixture", symbol: "", color: "", isEnabled: true, workflows: rows,
    )
    return ConfigurationFile(
      configurations: [.init(id: "c", name: "Fixture", groups: [group])], requiresActivationReview: false,
    )
  }

  private func publish(
    _ file: ConfigurationFile,
  ) async throws -> (pending: ConfigurationDocument, reviewed: ConfigurationDocument) {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try file.encoded().write(to: url)
    #expect(ConfigurationFile.currentVersion == 1 && file.schemaVersion == ConfigurationFile.currentVersion)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try await ConfigurationWriter.NativePublication(upgrading: url, layout: layout).document
    #expect(pending.file?.schemaVersion == ConfigurationFile.nativeVersion)
    #expect(pending.file?.requiresActivationReview == true)
    return try await (pending, ConfigurationWriter.prepareActivationApproval(in: pending).document)
  }
}
