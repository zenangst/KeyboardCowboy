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
    "retained",
    "disabled",
    "extra",
    "repeat",
    "omitted",
    "shadowed",
    "wrongHost",
    "duplicate",
    "stale",
    "changedProcess",
    "unknown",
    "lost",
    "wrongResult",
    "ordinary",
    "ordinaryTriple",
    "ordinaryMissing",
    "ordinaryRepeat",
    "ordinaryShadowed",
    "ordinaryMoved",
  ])
  func `wrapper bridge uses the final exact nonrepeating owner and verifies launch identity`(
    _ scenario: String,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let uuid = UUID().uuidString
    let host = "com.apple.Safari.WebApp"
    let ordinary = scenario.hasPrefix("ordinary")
    let id = ordinary ? "org.example.Fixture" : "\(host).\(uuid)"
    let url = URL(filePath: "/Fixture.app", directoryHint: .isDirectory)
    let executable = URL(filePath: ordinary ? "/Fixture.app/Contents/MacOS/Fixture" : "/Host.app/Contents/MacOS/Host")
    let fixture = WrapperFixture(scenario: scenario, id: id, url: url, executable: executable)
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid],
    ]
    let command = makeWrapperCommand(id: id, scenario: scenario)
    let (initial, retained) = try await wrapperFile(fixture, command: command)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "bridge")
    var file = initial
    if scenario == "retained" { try preserveWrapperPayload(&file, address: address, retained: retained) }
    var launch = fixture.launchHost(info: info, host: host)
    guard let doc = try await fixture.approve(file, address: address, layout: layout, launch: launch) else { return }

    var approved = try #require(doc.file)
    let route = try #require(approved.approvedImportedKeyboardRoutes(layout: layout)["bridge"])
    _ = try #require(route.wrapperOpen)
    if scenario == "ordinaryTriple" { try verifyOrphanedBridge(approved, layout: layout, route: route) }
    if scenario == "ordinaryMoved" {
      launch.registrations = { _ in [.init(
        url: url,
        info: ["CFBundleIdentifier": id],
        executable: URL(filePath: "/Fixture.app/Contents/MacOS/Other"),
      )] }
    }
    #expect(route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
    #expect(approved.activationReview()
      .workflowsRequiringInlineShellApproval
      .contains { $0.id == "bridge" } == (scenario != "retained"))
    if scenario == "stale" {
      try approved.editWorkflow(at: address) { $0.commands[0].legacyPayload = .init(command + " ") }
      #expect(approved.approvedImportedKeyboardRoutes(layout: layout)["bridge"] == nil)
      return
    }
    try await verifyWrapperLaunch(fixture, app: app, launch: launch, doc: doc, route: route)
  }

  private func wrapperFile(
    _ fixture: WrapperFixture, command: String,
  ) async throws -> (ConfigurationFile, String) {
    let id = fixture.id, scenario = fixture.scenario
    let ordinary = scenario.hasPrefix("ordinary")
    let keys = ordinary ? #"{"key":"a","modifiers":["fn"]},{"key":"j"}"# +
      (scenario == "ordinaryTriple" ? #",{"key":"k"}"# : "") : #"{"key":"⇥","modifiers":["^"]},{"key":"j"}"#
    let options = scenario == "omitted"
      ? ""
      : #""allowRepeat":\#(scenario == "repeat" || scenario == "ordinaryRepeat"),"#
    let retained = open.replacingOccurrences(of: "com.apple.finder", with: id)
      .replacingOccurrences(of: "/System/Library/CoreServices/Finder.app", with: "/Missing.app")
    let sibling = open.replacingOccurrences(of: "\"cmd\"", with: "\"disabled\"").replacingOccurrences(
      of: "\"enabled\":true",
      with: "\"enabled\":false",
    )
    let bridge = row(
      "bridge",
      keys,
      command: scenario == "retained" ? retained : (scenario == "disabled" ? sibling + "," : "") + command,
      options: options,
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"concurrent""#)
    let folder = #"{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let other = scenario == "ordinaryTriple" ? row(
      "other",
      #"{"key":"a","modifiers":["fn"]},{"key":"f"},{"key":"b"}"#,
      command: folder,
    ) : row("other", keys)
    let draft = try await imported(scenario == "shadowed" || scenario == "ordinaryShadowed" ? [bridge, other] : [
      other,
      bridge,
    ])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    return (file, retained)
  }

  private func preserveWrapperPayload(
    _ file: inout ConfigurationFile, address: ConfigurationWriter.WorkflowAddress, retained: String,
  ) throws {
    try file.editWorkflow(at: address) { workflow in
      guard case var .application(app) = workflow.commands[0].content else { return }

      app.modifiers = [.switchSpace]
      let row = workflow.commands[0]
      workflow.commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: row.isEnabled,
        kind: row.kind,
        content: .application(app),
        legacyPayload: .init(retained.replacingOccurrences(
          of: "\"open\"",
          with: "\"peek\"",
        )),
      )
    }
  }

  private struct WrapperFixture {
    let scenario: String
    let id: String
    let url: URL
    let executable: URL
    @MainActor func launchHost(info: [String: Any], host: String) -> ModeLaunchHost {
      let ordinary = scenario.hasPrefix("ordinary")
      var launch = ModeLaunchHost.native()
      launch.registrations = { bundle in
        if ordinary {
          return [.init(
            url: url,
            info: ["CFBundleIdentifier": id],
            executable: scenario == "ordinaryMissing" ? nil : executable,
          )]
        }
        if bundle == host {
          return scenario == "wrongHost" ? [] : [.init(
            url: URL(filePath: "/Host.app", directoryHint: .isDirectory),
            info: ["CFBundleIdentifier": host],
            executable: executable,
          )]
        }
        return Array(repeating: .init(url: url, info: info, executable: nil), count: scenario == "duplicate" ? 2 : 1)
      }
      return launch
    }

    @MainActor func approve(
      _ initial: ConfigurationFile, address: ConfigurationWriter.WorkflowAddress,
      layout: KeyCodeSystem.Layout.ShortcutLookup, launch: ModeLaunchHost,
    ) async throws -> ConfigurationDocument? {
      var file = initial
      func stage() throws -> ConfigurationFile {
        try file.stagingWrapperOpen(at: address, destination: url, layout: layout, registrations: launch.registrations)
      }
      if [
        "extra",
        "repeat",
        "omitted",
        "shadowed",
        "wrongHost",
        "duplicate",
        "ordinaryMissing",
        "ordinaryRepeat",
        "ordinaryShadowed",
      ].contains(scenario) {
        #expect(throws: ConfigurationWriter.SaveError.self) { try stage() }
        return nil
      }
      if scenario == "ordinaryTriple" {
        #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage() }
        #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
          try file.importOriginalKeyboardTrigger(
            at: .init(configurationID: "c", groupID: "g", workflowID: "other"),
            layout: layout,
          )
        }
        try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
        file.requiresActivationReview = false
        #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["other"])
        #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["bridge"] != nil)
      }
      let staged = try stage()
      #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
        .document
    }

    func process(_ pid: pid_t) -> GuardedApplicationLaunch.Process {
      GuardedApplicationLaunch.Process(
        pid: pid,
        launched: Date(),
        identifier: id,
        wrapper: url,
        executable: executable,
      )
    }
  }

  private func verifyOrphanedBridge(
    _ approved: ConfigurationFile, layout: KeyCodeSystem.Layout.ShortcutLookup,
    route: ConfigurationFile.ImportedKeyboardRoute,
  ) throws {
    #expect(approved.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["bridge"] == nil)
    var orphan = approved
    try orphan
      .editWorkflow(at: .init(configurationID: "c", groupID: "g", workflowID: "other")) {
        $0.importedKeyboardRoute = nil
      }
    var rules = [KeyboardTriggers.Rule]()
    _ = orphan.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(session.receive(route.keys[0].signature, at: .zero, frontmostBundleIdentifier: scope) == .noMatch)
  }

  private func verifyWrapperLaunch(
    _ fixture: WrapperFixture, app: NSRunningApplication, launch: ModeLaunchHost, doc: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute,
  ) async throws {
    let scenario = fixture.scenario
    let process = fixture.process(123), otherProcess = fixture.process(124)
    var launch = launch
    let review = try #require(route.wrapperOpen)
    if scenario == "changedProcess" {
      var running = process
      let changed = try await review.perform(
        inventory: .init(registrations: launch.registrations, running: { _ in [running] }),
        current: { true },
        sourceFocused: { true },
        focus: { _ in running = otherProcess; return nil },
        open: { _, _, _ in Issue.record("Unexpected retry"); return nil },
      )
      #expect(!changed)
      return
    }
    var opened = 0
    launch.running = { _ in scenario == "unknown" ? nil : opened == 0 ? [] : [process] }
    launch.open = { destination, activates, _ in
      #expect(destination == fixture.url && activates)
      opened += 1
      return scenario == "wrongResult" ? otherProcess : process
    }
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { scenario == "lost" },
      modeHost: launch,
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    if scenario == "disabled" { try verifyDisabledWrapper(doc) }
    if ["open", "retained", "disabled", "ordinary", "ordinaryTriple"].contains(scenario) {
      try await verifyWrapperKeys(app: app, runner: runner, doc: doc, route: route, opened: { opened })
      return
    }
    let result = try? await runner.run(
      "bridge",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
    )
    #expect(result != .succeeded)
    #expect(opened == (scenario == "wrongResult" ? 1 : 0))
  }

  private func verifyDisabledWrapper(_ doc: ConfigurationDocument) throws {
    var approved = try #require(doc.file)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "bridge")
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    try approved.editWorkflow(at: address) { $0.commands.removeFirst() }
    #expect(approved.approvedImportedKeyboardRoutes(layout: layout)["bridge"] == nil)
  }

  private func verifyWrapperKeys(
    app: NSRunningApplication, runner: ServiceRunner, doc: ConfigurationDocument,
    route: ConfigurationFile.ImportedKeyboardRoute, opened: () -> Int,
  ) async throws {
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var results = [Bool]()
    keyboard.replace(
      from: doc,
      activeModeID: nil,
      pressPeek: { _, _ in Issue.record("Unexpected Peek"); return nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unguarded dispatch") },
      runMatchedMenu: { id, target in
        let result = try? await runner.run(
          id,
          origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
          matchedApplication: target,
        )
        results.append(id == "bridge" && result == .succeeded)
      },
    )
    for key in route.keys {
      for (type, repeated) in [(CGEventType.keyDown, false), (.keyDown, true), (.keyUp, false)] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        #expect(tap.deliver(type: type, event: event) == nil)
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while results.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(results == [true] && opened() == 1)
  }

  private func makeWrapperCommand(
    id: String,
    scenario: String,
  ) -> String {
    let script =
      #"""
      #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run open.app \#(id) \#
      --switch-space
      """# +
      (scenario == "extra" ? " --extra" : "")
    return #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(script)"}},"meta":{"id":"cmd",\#
    "enabled":true,"name":""}}}
    """#
  }
}
