import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
@testable import WindowFeature
import WorkflowRuntime

extension LegacyKeyboardMigrationTests {
  @Test(arguments: [
    "open",
    "duplicate",
    "stale",
    "restored",
    "wrongProcess",
    "incomplete",
    "secure",
    "repeat",
    "shadowed",
  ])
  func `relocated application opens only the separately reviewed keyboard destination`(
    _ scenario: String,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".app")
    defer { try? FileManager.default.removeItem(at: missing) }
    let destination = URL(filePath: "/System/Library/CoreServices/Finder.app", directoryHint: .isDirectory)
    let command = open.replacingOccurrences(of: destination.path, with: missing.path)
    let key = #"{"key":"g","modifiers":["^","~"]}"#
    let source = row("relocate", key, command: command, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#)
    let draft = try await imported([source] + (scenario == "shadowed" ? [row("later", key)] : []), bundle: bundle)
    let file = try #require(draft.document.file)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "relocate")
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    guard let reviewed = try await stageRelocation(
      file: file,
      address: address,
      layout: layout,
      destination: destination,
      scenario: scenario,
    ) else { return }

    var activated = try #require(reviewed.file)
    let route = try #require(activated.approvedImportedKeyboardRoutes(layout: layout)["relocate"])
    #expect(route.relocatedOpen?.command.application.path == destination.path)
    let saved = try activated.workflow(at: address)
    #expect(saved.commands[0].editableOpenAppCommand?.application.path == missing.path)
    #expect(try saved.commands[0].legacyPayload?.source == file.workflow(at: address).commands[0].legacyPayload?.source)
    if scenario == "stale" {
      try activated.editWorkflow(at: address) { $0.commands[0].legacyPayload = .init(command + " ") }
      #expect(activated.approvedImportedKeyboardRoutes(layout: layout)["relocate"] == nil)
      return
    }
    try await runRelocation(
      app: app, scenario: scenario, paths: (missing, destination), reviewed: reviewed, route: route,
    )
  }

  private func runRelocation(
    app: NSRunningApplication, scenario: String, paths: (URL, URL), reviewed: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute,
  ) async throws {
    let (missing, destination) = paths
    let host = relocationHost(registration: .init(url: destination), missing: missing, scenario: scenario)
    var opened = [URL]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { scenario == "secure" },
      modeHost: host,
      openOriginalApplication: { url, id in
        #expect(id == "com.apple.finder")
        opened.append(url)
        return true
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(reviewed)
    if scenario ==
      "restored" { try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true) }
    if scenario == "open" {
      try await verifyRelocatedKey(
        app: app,
        runner: runner,
        reviewed: reviewed,
        route: route,
        opened: { opened },
      )
    } else {
      _ = try? await runner.run(
        "relocate",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
    }
    #expect(opened.map(\.path) == (scenario == "open" ? [destination.path] : []))
  }

  private func relocationHost(
    registration: GuardedApplicationLaunch.Registration,
    missing: URL,
    scenario: String,
  ) -> ModeLaunchHost {
    var host = ModeLaunchHost.native()
    host.registrations = { _ in Array(repeating: registration, count: scenario == "duplicate" ? 2 : 1) }
    host.running = { ids in
      if scenario == "incomplete" { return nil }
      if scenario == "wrongProcess" { return [.init(
        pid: 1,
        launched: Date(),
        identifier: ids[0],
        wrapper: missing,
        executable: missing,
      )] }
      return []
    }
    return host
  }

  private func verifyRelocatedKey(
    app: NSRunningApplication,
    runner: ServiceRunner,
    reviewed: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute,
    opened: () -> [URL],
  ) async throws {
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: reviewed,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected unguarded dispatch") },
      runMatchedMenu: { id, target in
        _ = try? await runner.run(
          id,
          origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
          matchedApplication: target,
        )
      },
    )
    let key = try #require(route.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    let deadline = ContinuousClock.now + .seconds(1)
    while opened().isEmpty, ContinuousClock.now < deadline { await Task.yield() }
  }

  private func stageRelocation(
    file: ConfigurationFile,
    address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    destination: URL,
    scenario: String,
  ) async throws -> ConfigurationDocument? {
    let registration = GuardedApplicationLaunch.Registration(url: destination)
    func stage(_ count: Int) throws -> ConfigurationFile {
      try file.stagingRelocatedOpen(at: address, destination: destination, layout: layout) { _ in Array(
        repeating: registration,
        count: count,
      ) }
    }
    #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) { try stage(2) }
    if scenario == "repeat" || scenario == "shadowed" {
      #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage(1) }
      return nil
    }
    let staged = try stage(1)
    #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    return try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
      .document
  }
}
