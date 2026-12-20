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

/// The locked session's frontmost process can be loginwindow, which has no launch date.
@MainActor
func injectedKeyboardTarget(excluding bundle: String? = nil) throws -> NSRunningApplication {
  try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && $0.bundleIdentifier != nil && $0.bundleIdentifier != bundle && !$0.isTerminated && $0
      .processIdentifier != getpid()
  })
}

@MainActor
struct LegacyKeyboardMigrationTests {
  private let open = #"""
  {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder",\#
  "displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"cmd","enabled":true,\#
  "name":"Open"}}}
  """#
  private let space = #"{"key":"Space","modifiers":["fn"]}"#
  private let scope = "org.example.Source"

  private func row(_ id: String, _ keys: String, command: String? = nil, options: String = "") -> String {
    #"""
    { "id":"\#(id)", "name":"Open", "commands":[\#(command ?? open)], \#
    "trigger":{"keyboardShortcuts":{\#(options)"shortcuts":[\#(keys)]}} }
    """#
  }

  private func imported(
    _ rows: [String],
    bundle: String? = nil,
    groupID: String = "g"
  ) async throws -> ConfigurationWriter.LegacyImport {
    let json = #"""
    [{"id":"c","name":"Config","groups":[{"id":"\#(groupID)","name":"Group",\#
    "rule":{"allowedBundleIdentifiers":["\#(bundle ?? scope)"]},"workflows":[\#(rows.joined(separator: ","))]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }

  @Test(arguments: [
    "open",
    "duplicate",
    "stale",
    "restored",
    "wrongProcess",
    "incomplete",
    "secure",
    "repeat",
    "shadowed"
  ])
  func `relocated application opens only the separately reviewed keyboard destination`(
    _ scenario: String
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
    let registration = GuardedApplicationLaunch.Registration(url: destination)
    func stage(_ count: Int) throws -> ConfigurationFile {
      try file.stagingRelocatedOpen(at: address, destination: destination, layout: layout) { _ in Array(
        repeating: registration,
        count: count
      ) }
    }
    #expect(throws: ConfigurationWriter.SaveError.invalidOpenApplication) { try stage(2) }
    if scenario == "repeat" || scenario == "shadowed" {
      #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage(1) }
      return
    }
    let staged = try stage(1)
    #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let reviewed = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded())).document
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
    var host = ModeLaunchHost.native()
    host.registrations = { _ in Array(repeating: registration, count: scenario == "duplicate" ? 2 : 1) }
    host.running = { ids in
      if scenario == "incomplete" { return nil }
      if scenario == "wrongProcess" { return [.init(
        pid: 1,
        launched: Date(),
        identifier: ids[0],
        wrapper: missing,
        executable: missing
      )] }
      return []
    }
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
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(reviewed)
    if scenario ==
      "restored" { try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true) }
    if scenario == "open" {
      let (keyboard, tap) = try playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      try keyboard.replace(
        from: reviewed,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected unguarded dispatch") },
        runMatchedMenu: { id, target in
          _ = try? await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target
          )
        }
      )
      let key = try #require(route.keys.first)
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      let deadline = ContinuousClock.now + .seconds(1)
      while opened.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    } else {
      _ = try? await runner.run(
        "relocate",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    }
    #expect(opened.map(\.path) == (scenario == "open" ? [destination.path] : []))
  }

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
    "ordinaryMoved"
  ])
  func `wrapper bridge uses the final exact nonrepeating owner and verifies launch identity`(
    _ scenario: String
  ) async throws {
    let app = try injectedKeyboardTarget()
    let uuid = UUID().uuidString
    let host = "com.apple.Safari.WebApp"
    let ordinary = scenario.hasPrefix("ordinary")
    let id = ordinary ? "org.example.Fixture" : "\(host).\(uuid)"
    let url = URL(filePath: "/Fixture.app", directoryHint: .isDirectory)
    let executable = URL(filePath: ordinary ? "/Fixture.app/Contents/MacOS/Fixture" : "/Host.app/Contents/MacOS/Host")
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid]
    ]
    let script =
      #"""
      #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run open.app \#(id) \#
      --switch-space
      """# +
      (scenario == "extra" ? " --extra" : "")
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(script)"}},"meta":{"id":"cmd",\#
    "enabled":true,"name":""}}}
    """#
    let keys = ordinary ? #"{"key":"a","modifiers":["fn"]},{"key":"j"}"# +
      (scenario == "ordinaryTriple" ? #",{"key":"k"}"# : "") : #"{"key":"⇥","modifiers":["^"]},{"key":"j"}"#
    let options = scenario == "omitted"
      ? ""
      : #""allowRepeat":\#(scenario == "repeat" || scenario == "ordinaryRepeat"),"#
    let retained = open.replacingOccurrences(of: "com.apple.finder", with: id)
      .replacingOccurrences(of: "/System/Library/CoreServices/Finder.app", with: "/Missing.app")
    let sibling = open.replacingOccurrences(of: "\"cmd\"", with: "\"disabled\"").replacingOccurrences(
      of: "\"enabled\":true",
      with: "\"enabled\":false"
    )
    let bridge = row(
      "bridge",
      keys,
      command: scenario == "retained" ? retained : (scenario == "disabled" ? sibling + "," : "") + command,
      options: options
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"concurrent""#)
    let folder = #"{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let other = scenario == "ordinaryTriple" ? row(
      "other",
      #"{"key":"a","modifiers":["fn"]},{"key":"f"},{"key":"b"}"#,
      command: folder
    ) : row("other", keys)
    let draft = try await imported(scenario == "shadowed" || scenario == "ordinaryShadowed" ? [bridge, other] : [
      other,
      bridge
    ])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "bridge")
    if scenario == "retained" {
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
            with: "\"peek\""
          ))
        )
      }
    }
    var launch = ModeLaunchHost.native()
    launch.registrations = { bundle in
      if ordinary {
        return [.init(
          url: url,
          info: ["CFBundleIdentifier": id],
          executable: scenario == "ordinaryMissing" ? nil : executable
        )]
      }
      if bundle == host {
        return scenario == "wrongHost" ? [] : [.init(
          url: URL(filePath: "/Host.app", directoryHint: .isDirectory),
          info: ["CFBundleIdentifier": host],
          executable: executable
        )]
      }
      return Array(repeating: .init(url: url, info: info, executable: nil), count: scenario == "duplicate" ? 2 : 1)
    }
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
      "ordinaryShadowed"
    ].contains(scenario) {
      #expect(throws: ConfigurationWriter.SaveError.self) { try stage() }
      return
    }
    if scenario == "ordinaryTriple" {
      #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try stage() }
      #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
        try file.importOriginalKeyboardTrigger(
          at: .init(configurationID: "c", groupID: "g", workflowID: "other"),
          layout: layout
        )
      }
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      file.requiresActivationReview = false
      #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["other"])
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["bridge"] != nil)
    }
    let staged = try stage()
    #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let doc = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
      .document
    var approved = try #require(doc.file)
    let route = try #require(approved.approvedImportedKeyboardRoutes(layout: layout)["bridge"])
    let review = try #require(route.wrapperOpen)
    if scenario == "ordinaryTriple" {
      #expect(approved.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["bridge"] == nil)
      var orphan = approved
      try orphan
        .editWorkflow(at: .init(configurationID: "c", groupID: "g", workflowID: "other")) {
          $0.importedKeyboardRoute = nil }
      var rules = [KeyboardTriggers.Rule]()
      _ = orphan.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(route.keys[0].signature, at: .zero, frontmostBundleIdentifier: scope) == .noMatch)
    }
    if scenario == "ordinaryMoved" {
      launch.registrations = { _ in [.init(
        url: url,
        info: ["CFBundleIdentifier": id],
        executable: URL(filePath: "/Fixture.app/Contents/MacOS/Other")
      )] }
    }
    #expect(route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
    #expect(approved.activationReview().workflowsRequiringInlineShellApproval
      .contains { $0.id == "bridge" } == (scenario != "retained"))
    if scenario == "stale" {
      try approved.editWorkflow(at: address) { $0.commands[0].legacyPayload = .init(command + " ") }
      #expect(approved.approvedImportedKeyboardRoutes(layout: layout)["bridge"] == nil)
      return
    }
    let process = GuardedApplicationLaunch.Process(
      pid: 123,
      launched: Date(),
      identifier: id,
      wrapper: url,
      executable: executable
    )
    let otherProcess = GuardedApplicationLaunch.Process(
      pid: 124,
      launched: Date(),
      identifier: id,
      wrapper: url,
      executable: executable
    )
    if scenario == "changedProcess" {
      var running = process
      let changed = try await review.perform(
        registrations: launch.registrations,
        running: { _ in [running] },
        current: { true },
        sourceFocused: { true },
        focus: { _ in running = otherProcess; return nil },
        open: { _, _, _ in Issue.record("Unexpected retry"); return nil }
      )
      #expect(!changed)
      return
    }
    var opened = 0
    launch.running = { _ in scenario == "unknown" ? nil : opened == 0 ? [] : [process] }
    launch.open = { destination, activates, _ in
      #expect(destination == url && activates)
      opened += 1
      return scenario == "wrongResult" ? otherProcess : process
    }
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { scenario == "lost" },
      modeHost: launch,
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    if scenario == "disabled" {
      try approved.editWorkflow(at: address) { $0.commands.removeFirst() }
      #expect(approved.approvedImportedKeyboardRoutes(layout: layout)["bridge"] == nil)
    }
    if ["open", "retained", "disabled", "ordinary", "ordinaryTriple"].contains(scenario) {
      let (keyboard, tap) = try playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var results = [Bool]()
      try keyboard.replace(
        from: doc,
        activeModeID: nil,
        pressPeek: { _, _ in Issue.record("Unexpected Peek"); return nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unguarded dispatch") },
        runMatchedMenu: { id, target in
          let result = try? await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target
          )
          results.append(id == "bridge" && result == .succeeded)
        }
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
      #expect(results == [true] && opened == 1)
      return
    }
    let result = try? await runner.run(
      "bridge",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(result != .succeeded)
    #expect(opened == (scenario == "wrongResult" ? 1 : 0))
  }

  @Test(arguments: ["record", "remove"])
  func `navigation macro needs exact side and reviewed window`(_ action: String) async throws {
    let app = try injectedKeyboardTarget()
    let command = #"""
    {"builtInCommand":{"kind":{"macro":{"action":{"id":"slot","kind":{"\#(action)":{}}}}},"meta":{"id":"step",\#
    "name":"Macro","enabled":true}}}
    """#
    let stroke = #"{"key":"j","modifiers":["r~","r@"]}"#
    let draft = try await imported([
      row("macro", stroke, command: command)
        .replacingOccurrences(of: #""id":"macro""#, with: #""id":"macro","execution":"concurrent""#)
    ])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["macro"])
    #expect(route.navigationMacro?.remove == (action == "remove"))
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    var secure = false
    var calls = 0
    var valid: (() -> Bool)?
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { secure },
      presentMacros: { _, remove, target, window, check in
        #expect(remove == (action == "remove") && target == app && window == 7 && check())
        calls += 1
        valid = check
        return nil
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("macro") }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("macro", origin: origin, matchedApplication: app)
    }
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
        )
      },
      frontmost: { app },
      canPost: { true },
      hasAccess: { true },
      secureInput: { secure },
      frontWindow: { _ in 7 },
      postReplay: { _, _ in Issue.record("Unexpected replay") }
    )
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runWindow: { id, target, window in
        do { _ = try await runner.run(
          id,
          origin: origin,
          matchedApplication: target,
          matchedWindowID: window
        ) }
        catch { Issue.record(error) }
      }
    )
    let context = try #require(tap)
    let key = route.keys[0]
    func press(_ flags: CGEventFlags, pid: Int64 = 0) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = flags
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      let consumed = context.deliver(type: .keyDown, event: event) == nil
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
      return consumed
    }
    let right = CGEventFlags(rawValue: key.flags)
    #expect(try !press([
      .maskNonCoalesced,
      KeyboardTriggers.Modifier.leftOption.flags,
      KeyboardTriggers.Modifier.leftCommand.flags
    ]))
    #expect(try !press(right, pid: 42))
    secure = true
    #expect(try !press(right))
    secure = false
    #expect(try press(right))
    let end = ContinuousClock.now + .seconds(1)
    while calls == 0, ContinuousClock.now < end { await Task.yield() }
    #expect(calls == 1 && valid?() == true)
    runner.setWorkflowsEnabled(false)
    runner.setWorkflowsEnabled(true)
    #expect(valid?() == false)
    file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(command.replacingOccurrences(
      of: "slot",
      with: "other"
    ))
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["macro"] == nil)
  }

  @Test func `unsupported built-ins do not acquire a trigger or expose a shadowed repeat action`() async throws {
    func builtin(_ id: String, _ key: String, _ kind: String, passthrough: Bool = false) -> String {
      row(
        id,
        #"{"key":"\#(key)"}"#,
        command: #"{"builtInCommand":{"kind":{\#(kind)},"meta":{"id":"step","name":"Action","enabled":true}}}"#,
        options: passthrough ? #""passthrough":true,"# : ""
      )
    }
    let repeatKind = #""repeatLastWorkflow":{}"#
    let draft = try await imported([
      builtin("repeat", "g", repeatKind),
      builtin("shadowed", "q", repeatKind),
      builtin("record", "q", #""macro":{"action":{"id":"a","kind":{"record":{}}}}"#),
      builtin("remove", "r", #""macro":{"action":{"id":"b","kind":{"remove":{}}}}"#),
      builtin("switcher", "w", #""windowSwitcher":{}"#),
      builtin(
        "missing",
        "n",
        #""userMode":{"action":"enable","mode":{"id":"unknown","name":"Missing","isEnabled":true}}"#,
        passthrough: true
      ),
      builtin("disabled", "t", #""commandLine":{"action":{"argument":{"contents":""}}}"#)
        .replacingOccurrences(of: #""id":"disabled""#, with: #""id":"disabled","disabled":true"#),
    ])
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["repeat"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let runner = ServiceRunner { Issue.record("Unexpected editor launch") }
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    for (id, key) in [("record", "q"), ("remove", "r"), ("switcher", "w"), ("missing", "n"), ("disabled", "t")] {
      let code = try #require(layout.keyCode(for: key))
      let signature = KeyboardTriggers.Signature(keyCode: UInt16(code), flags: CGEventFlags.maskNonCoalesced.rawValue)
      #expect(session.keyDown(signature, isRepeat: false, bundle: scope).disposition == .passThrough)
      session.keyUp()
      let failure: ServiceIPC.Failure = id == "disabled" ? .workflowDisabled : .unsupportedWorkflow
      await #expect(throws: failure) { try await runner.run(id, origin: .keyboardTrigger(processIdentifier: 1)) }
    }
    let key = try #require(routes["repeat"]?.keys.first?.signature)
    let decision = session.keyDown(key, isRepeat: false, bundle: scope)
    guard case let .exact(id) = decision.match else { Issue.record("Expected Repeat Last"); return }

    #expect(decision.disposition == .suppress)
    #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: 1)) == .noOp)
    #expect(runner.legacyUserModes.enabledModes.isEmpty)
  }

  @Test func `import review and original keyboard dispatch preserve the whole scoped family`() async throws {
    let draft = try await imported([
      row("single", #"{"key":"g","modifiers":["@"]}"#),
      row("one", space + #",{"key":"/"},{"key":"d"}"#),
      row("two", space + #",{"key":","},{"key":","}"#),
    ])
    let file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.requiresSeparateActivationReview && file.requiresActivationReview)
    #expect(KeyboardActivation.importedSession(file: file, layout: layout) == nil)
    let review = file.activationReview()
    #expect(review.runnableWorkflows.compactMap(\.importedKeyboardRoute).count == 3)
    #expect(review.legacyTriggerWorkflows.isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let active = try #require(approved.file)
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    let one = try #require(routes["one"]).keys.map(\.signature)
    let two = try #require(routes["two"]).keys.map(\.signature)
    let single = try #require(routes["single"]?.keys.first?.signature)
    #expect(one.count == 3 && two.count == 3)
    #expect(one.first == .init(
      keyCode: UInt16(kVK_Space),
      flags: CGEventFlags([.maskNonCoalesced, .maskSecondaryFn]).rawValue
    ))
    #expect(try active.workflowForRun("one").trigger?.source.contains(#""key":"/""#) == true)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(one[0], isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
    #expect(session.keyDown(one[0], isRepeat: false, bundle: scope).match == .partial)
    #expect(session.keyDown(one[1], isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
    #expect(session.keyDown(one[2], isRepeat: false, bundle: scope).match == .noMatch)
    #expect(session.keyDown(one[0], isRepeat: false, bundle: scope).disposition == .suppress)
    session.keyUp()
    #expect(session.keyDown(one[1], isRepeat: false, bundle: scope).match == .partial)
    session.keyUp()
    let finish = session.keyDown(one[2], isRepeat: false, bundle: scope)
    #expect(finish.match == .exact("one") && finish.disposition == .suppress)
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).match == .noMatch)
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).disposition == .suppress)
    session.keyUp()
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).disposition == .passThrough)
    #expect(session.keyDown(two[0], isRepeat: false, bundle: scope).match == .partial)
    let fallback = session.keyDown(single, isRepeat: false, bundle: scope)
    #expect(fallback.match == .exact("single") && fallback.immediateReplay == nil)
    #expect(session.keyDown(two[0], isRepeat: false, bundle: scope).match == .partial)
    let escape = KeyboardTriggers.Signature(keyCode: UInt16(kVK_Escape), flags: CGEventFlags.maskNonCoalesced.rawValue)
    #expect(session.keyDown(escape, isRepeat: false, bundle: scope).disposition == .suppress)
    #expect(session.keyDown(two[1], isRepeat: false, bundle: scope).match == .noMatch)
    for key in two.dropLast() {
      #expect(session.keyDown(key, isRepeat: false, bundle: scope).match == .partial)
      session.keyUp()
    }
    let last = try #require(two.last)
    #expect(session.keyDown(last, isRepeat: false, bundle: scope).match == .exact("two"))
    var paths: [String] = []
    let runner = ServiceRunner(runApplication: { _, _, _ in
      Issue.record("Used bundle-ID lookup"); return false
    }, openOriginalApplication: { url, _ in paths.append(url.path); return true }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let pid = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    if case let .exact(id) = finish.match {
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
    }
    #expect(paths == ["/System/Library/CoreServices/Finder.app"])
    var conflicting = active
    // An edit after import cannot install a reviewed branch alongside a changed sibling.
    conflicting.configurations[0].groups[0].workflows[2].trigger = try active.workflowForRun("one").trigger
    #expect(Set(conflicting.approvedImportedKeyboardRoutes(layout: layout).keys) == ["single"])
  }

  @Test(arguments: [false, true], [false, true])
  func `scoped two stroke shortcuts dispatch pairs and approved menus without fallback`(
    remappedControl: Bool,
    approvedMenu: Bool
  ) async throws {
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"},{"key":"d",\#
    "modifiers":["@"]},{"key":"g"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Close"},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let root = #"{"key":"w","modifiers":["^"]}"#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let draft = try await imported([
      row("plain", root + #",{"key":"h"}"#, command: output, options: #""allowRepeat":false,"#),
      row(
        "held-modifier",
        root + #",{"key":"h","modifiers":["^"]}"#,
        command: output,
        options: #""allowRepeat":false,"#
      ),
      row("menu-sibling", root + #",{"key":"w"}"#, command: menu, options: #""allowRepeat":false,"#),
      row("standalone", #"{"key":"z","modifiers":["@"]}"#),
      row("sibling-standalone", #"{"key":"w"}"#),
    ], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let increment = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
      if !approvedMenu { $0.configurations[0].groups[0].workflows[2].importedKeyboardRoute = nil }
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: increment.document).document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    let expectedRoutes: Set = ["plain", "held-modifier", "standalone", "sibling-standalone"]
    try #require(Set(routes.keys) == expectedRoutes.union(approvedMenu ? ["menu-sibling"] : []))
    let plain = try #require(routes["plain"])
    #expect(plain.claimsSharedPrefix == true && plain.dispatchesRepeat == nil)

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    var addControl = false
    try keyboard.startRemapping(remap: { event in
      if addControl, let flags = ModifierRemapInput.control.replacingPressedState(in: event.event.flags, with: true) {
        event.event.flags = flags
      }
      return true
    }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let context = try #require(tap)
    var delivered: [ServiceRunner.Action] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { delivered.append($0) },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
        catch { Issue.record(error) }
      }, runMatchedMenu: { id, target in
        #expect(target == app)
        do {
          #expect(try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target
          ) == .succeeded)
        } catch { Issue.record(error) }
      }
    )
    func send(_ signature: KeyboardTriggers.Signature, repeat isRepeat: Bool = false) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
      event.flags = CGEventFlags(rawValue: signature.flags)
      addControl = remappedControl && event.flags.contains(.maskControl)
      defer { addControl = false }
      if addControl {
        event.flags = try #require(ModifierRemapInput.control.replacingPressedState(in: event.flags, with: false))
      }
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let consumed = context.deliver(type: .keyDown, event: event) == nil
      if isRepeat {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(context.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      }
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
      return consumed
    }
    func waitForActions(_ count: Int) async throws {
      let deadline = ContinuousClock.now + .seconds(1)
      while delivered.count < count, ContinuousClock.now < deadline { await Task.yield() }
      try #require(delivered.count == count)
    }
    let rootKey = plain.keys[0].signature
    #expect(try send(rootKey))
    #expect(try send(#require(routes["sibling-standalone"]).keys[0].signature, repeat: approvedMenu))
    if approvedMenu {
      try await waitForActions(1)
      guard case let .originalMenuBar(command) = delivered.removeFirst() else {
        Issue.record("Expected one captured-app menu action")
        return
      }

      #expect(command.tokens == [.menuItem(name: "File"), .menuItem(name: "Close")])
      await Task.yield()
    }
    #expect(try send(rootKey))
    #expect(try send(#require(routes["standalone"]).keys[0].signature))
    try await waitForActions(1)
    guard case .originalApplication = delivered[0] else {
      Issue.record("Genuine miss did not retry the standalone shortcut")
      return
    }

    for (index, id) in ["plain", "held-modifier"].enumerated() {
      let route = try #require(routes[id])
      try await Task.sleep(for: .milliseconds(25))
      #expect(try send(rootKey))
      #expect(try send(route.keys[1].signature, repeat: true))
      try await waitForActions(index + 2)
      if case let .keyboardSequence(sequence) = delivered[index + 1] {
        #expect(sequence == route.generatedKeyboardSequence)
      } else { Issue.record("Available leaf did not dispatch the saved key pairs") }
    }
  }

  @Test(arguments: [
    #"{"key":"o","modifiers":["r~"]}"#,
    #"{"key":"⎋","modifiers":["fn"]},{"key":"v","modifiers":["fn"]}"#
  ])
  func `literal text shortcuts target the captured app and never submit`(keys: String) async throws {
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"ø","mode":"Typing","actions":[],"meta":{"id":"t",\#
    "name":"Letter","enabled":true}}}}}}
    """#
    let submit = text.replacingOccurrences(of: #""actions":[]"#, with: #""actions":["insertEnter"]"#)
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let newline = text.replacingOccurrences(of: "ø", with: #"first\u2028second"#)
    let draft = try await imported(
      [
        row("letter", keys, command: text),
        row("submit", #"{"key":"f","modifiers":["@"]}"#, command: submit),
        row("newline", #"{"key":"j","modifiers":["@"]}"#, command: newline)
      ],
      bundle: #require(app.bundleIdentifier)
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var candidate = try #require(draft.document.file)
    try candidate.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let document = try ConfigurationReader.parse(JSONEncoder().encode(candidate))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["submit"] == nil)
    #expect(routes["newline"] == nil)
    let route = try #require(routes["letter"])
    #expect(route.textDigest != nil)
    var delivered: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        guard case let .text(insertion) = action else { Issue.record("Unexpected action"); return }

        delivered.append(insertion.input)
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("letter", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing application target") },
      runMatchedMenu: { id, target in
        do {
          _ = try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target
          )
        } catch { Issue.record(error) }
      }
    )
    let context = try #require(tap)
    for key in route.keys {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = CGEventFlags(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(context.deliver(type: .keyDown, event: event) == nil)
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["ø"])
  }

  @Test(arguments: ["held", "submit", "untimedOwner", "duplicate", "differentDelay"])
  func `timed keypad text follows a reserved Control leaf only while Space stays down`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let root = #"{"key":"Space","modifiers":["^"]},"#
    let plus = #"{"key":"+"}"#
    let actions = scenario == "submit" ? #"["insertEnter"]"# : "[]"
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"sample ","mode":"Instant","actions":\#(actions),\#
    "meta":{"id":"t","name":"","enabled":true}}}}}}
    """#
    let delay = #""holdDuration":0.05,"#
    let blocked = #"{"futureCommand":{}}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let terminal = #"{"key":"u","modifiers":["^"]}"#
    let draft = try await imported([
      row("standalone", terminal, command: menu),
      row("incoming", #"{"key":"w","modifiers":["^"]},"# + terminal, command: blocked),
      row(
        "retained",
        root + terminal,
        command: blocked,
        options: delay + #""allowRepeat":false,"keepLastPartialMatch":true,"#
      ),
      row("plain", root + #"{"key":"d"},{"key":"d"}"#, command: blocked),
      row("insert", root + plus, command: text, options: delay),
      row(
        "owner",
        root + (scenario == "duplicate" ? plus : #"{"key":","},{"key":"r"}"#),
        command: scenario == "held" ? menu : blocked,
        options: scenario == "untimedOwner" ? "" : scenario == "differentDelay" ? #""holdDuration":0.1,"# : delay
      ),
    ], bundle: #require(app.bundleIdentifier))
    var file = try #require(draft.document.file)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    guard scenario == "held", layout.triggerKeyCode(for: "+", matchDisplayValue: true) == kVK_ANSI_KeypadPlus else {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }

    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["insert", "standalone", "owner"])
    let nested = try #require(routes["owner"])
    #expect(nested.sharedMenuLeaf == true && nested.dispatchesRepeat == true)
    #expect(routes["standalone"]?.guardedIncomingPaths?.count == 2)
    var unowned = try #require(approved.file)
    let index = try #require(unowned.configurations[0].groups[0].workflows.firstIndex { $0.id == "insert" })
    unowned.configurations[0].groups[0].workflows[index].importedKeyboardRoute = nil
    var rules: [KeyboardTriggers.Rule] = []
    let isolated = unowned.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    #expect(isolated.isEmpty)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(session
      .receive(nested.keys[0].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .noMatch)
    let route = try #require(routes["insert"])
    #expect(route.textDigest != nil && route.prefixHoldMilliseconds == 57 && route.dispatchesRepeat == nil)
    var delivered: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        guard case let .text(value) = action else { Issue.record("Unexpected action"); return }

        delivered.append(value.input)
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
        )
      },
      frontmost: { app },
      canPost: { true },
      hasAccess: { true },
      secureInput: { false },
      postReplay: { _, _ in Issue.record("Unexpected replay") }
    )
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var menus = 0
    var nestedMenus = 0
    var insertionFinished = false
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, target in
        if id == "standalone" { menus += 1; return }
        if id == "owner" { nestedMenus += 1; return }
        do {
          _ = try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target
          )
          insertionFinished = true
        } catch { Issue.record(error) }
      }
    )
    let context = try #require(tap)
    func send(_ code: Int, _ type: CGEventType, flags: UInt64, repeated: Bool = false) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
      event.type = type
      event.flags = CGEventFlags(rawValue: flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
      let result = context.deliver(type: type, event: event)
      if type != .flagsChanged { #expect(result == nil) }
    }
    let control = route.keys[0].flags, keypad = route.keys[1].flags
    try send(kVK_Space, .keyDown, flags: control)
    try await Task.sleep(for: .milliseconds(80))
    try send(kVK_ANSI_U, .keyDown, flags: control)
    try send(kVK_ANSI_U, .keyUp, flags: control)
    try send(kVK_Control, .flagsChanged, flags: CGEventFlags.maskNonCoalesced.rawValue)
    try send(kVK_ANSI_KeypadPlus, .keyDown, flags: keypad)
    try send(kVK_ANSI_KeypadPlus, .keyDown, flags: keypad, repeated: true)
    try send(kVK_ANSI_KeypadPlus, .keyUp, flags: keypad)
    try send(kVK_Space, .keyUp, flags: CGEventFlags.maskNonCoalesced.rawValue)
    let deadline = ContinuousClock.now + .seconds(1)
    while !insertionFinished, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["sample "])
    #expect(menus == 0)
    try send(kVK_ANSI_U, .keyDown, flags: control)
    while menus == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(menus == 1)
    try send(kVK_ANSI_U, .keyDown, flags: control, repeated: true)
    while menus == 1, ContinuousClock.now < deadline { await Task.yield() }
    try send(kVK_ANSI_U, .keyUp, flags: control)
    #expect(menus == 2)
    try send(kVK_Space, .keyDown, flags: control)
    try await Task.sleep(for: .milliseconds(80))
    try send(kVK_Control, .flagsChanged, flags: CGEventFlags.maskNonCoalesced.rawValue)
    let middle = nested.keys[1], last = nested.keys[2]
    try send(Int(middle.code), .keyDown, flags: middle.flags)
    try send(Int(middle.code), .keyUp, flags: middle.flags)
    for index in 0 ... 1 {
      try send(Int(last.code), .keyDown, flags: last.flags, repeated: index == 1)
      let end = ContinuousClock.now + .seconds(1)
      while nestedMenus <= index, ContinuousClock.now < end { await Task.yield() }
    }
    try send(Int(last.code), .keyUp, flags: last.flags)
    try send(kVK_Space, .keyUp, flags: last.flags)
    #expect(nestedMenus == 2)
  }

  @Test(arguments: [false, true], ["success", "noop", "focus"])
  func `concurrent key rows dispatch complete sequences and stop on lost focus`(
    shared: Bool,
    scenario: String
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func chain(_ id: String, _ key: String, last: String) -> String {
      let trigger = shared ? #"""
      {"key":"⎋","modifiers":["fn"]},{"key":"\#(key)","modifiers":["fn"]}
      """# : #"{"key":"\#(key)","modifiers":["@"]}"#
      let outputs = shared ? [["a", "b"], ["c", "d"], [last]] : [["a"], [last]]
      let commands = outputs.enumerated().map { index, labels in
        let keys = labels.map { #"{"key":"\#($0)","modifiers":["@"]}"# }.joined(separator: ",")
        return #"""
        {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(keys)]}}},\#
        "meta":{"id":"step\#(index)","name":"Key","enabled":true}}}
        """#
      }
      return row(id, trigger, command: commands.joined(separator: ","))
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"concurrent""#)
    }
    let draft = try await imported(
      [chain("ok", "e", last: "f"), chain("submit", "j", last: "↩")],
      bundle: app.bundleIdentifier
    )
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["ok"])
    #expect(routes["submit"] == nil && route.concurrentKeys == true && route.concurrentMenus == nil)
    #expect(route.dispatchesRepeat == true && !route.usesPlaybackEdges && (route.claimsSharedPrefix == true) == shared)
    file.configurations[0].groups[0].workflows[0].execution = "serial"
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["ok"] == nil)
    var calls: [[String]] = []
    let runner = ServiceRunner(
      frontmostApplication: { scenario == "focus" && !calls.isEmpty ? nil : app },
      hasAccessibility: { true },
      canPost: { true },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        calls.append(sequence.layoutPlayback?.keys.map(\.label) ?? [])
        return scenario != "noop"
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    do {
      _ = try await runner.run(
        "ok",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    } catch { #expect(scenario == "focus") }
    let expected = shared ? [["a", "b"], ["c", "d"], ["f"]] : [["a"], ["f"]]
    #expect(calls == (scenario == "success" ? expected : [expected[0]]))
  }

  @Test(arguments: [0, 1, 2, 3], [false, true])
  func `serial keyboard triples stop at the first unchanged step`(successes: Int, shared: Bool) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func triple(_ id: String, _ key: String, _ last: String, lane: String = "serial") -> String {
      let commands = ["⎋", "g", last]
        .enumerated()
        .map { index, label in
          #"""
          {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)"}]}}},\#
          "meta":{"id":"step\#(index)","name":"Key","enabled":true,"delay":5}}}
          """#
        }
        .joined(separator: ",")
      let trigger = shared
        ? #"{"key":"⎋","modifiers":["fn"]},{"key":"\#(key)"}"#
        : #"{"key":"\#(key)","modifiers":["@"]}"#
      return row(id, trigger, command: commands)
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(lane)""#)
    }
    let draft = try await imported(
      [triple("ok", "e", "⇥"), triple("submit", "j", "↩"), triple("parallel", "u", "⇥", lane: "concurrent")],
      bundle: app.bundleIdentifier
    )
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) })
    try #require(Set(routes.keys) == ["ok"] && routes["ok"]?.dispatchesRepeat == true)
    if shared {
      let keys = try #require(routes["ok"]?.keys)
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: "org.example.Other") == .noMatch)
      #expect(session
        .receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .partial)
      #expect(session
        .receive(keys[1].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .exact("ok"))
      let blocked = try #require(rules.first { $0.workflowID == "submit" }?.continuation.first)
      #expect(session
        .receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .partial)
      #expect(session.receive(blocked, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .unavailable)
    }
    var calls: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app && sequence.meta.delay == 5)
        calls.append(sequence.meta.id)
        return calls.count <= successes
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    _ = try await runner.run(
      "ok",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(calls == Array(["step0", "step1", "step2"].prefix(successes + 1)))
  }

  @Test(arguments: ["menu", "text", "key"])
  func `serial keyboard pairs require explicit review and a successful first step`(kind: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func key(_ id: String, _ label: String) -> String {
      #"""
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)"}]}}},\#
      "meta":{"id":"\#(id)","name":"Key","enabled":true}}}
      """#
    }
    let first = switch kind {
    case "menu": #"""
      {"menuBarCommand":{"meta":{"id":"start","name":"Menu","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
      {"menuItem":{"name":"Select All"}}]}}
      """#
    case "text": #"""
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"()","mode":"Typing","actions":[],"meta":{"id":"start",\#
      "name":"Insert","enabled":true}}}}}}
      """#
    default: key("start", "a")
    }
    func pair(_ id: String, _ trigger: String, _ output: String, execution: String = "serial") -> String {
      row(
        id,
        #"{"key":"\#(trigger)","modifiers":["@"]}"#,
        command: first + "," + key("end", output),
        options: #""allowRepeat":false,"#
      )
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
    }
    let draft = try await imported(
      [pair("pair", "g", "←"), pair("submit", "b", "↩"), pair("parallel", "m", "←", execution: "concurrent")],
      bundle: app.bundleIdentifier
    )
    let before = try #require(draft.document.file)
    #expect(!before.hasImportedKeyboardRoutes)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    #expect(pending.file?.requiresActivationReview == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let expected: Set<String> = kind == "key" ? ["pair", "parallel"] : ["pair"]
    try #require(Set(routes.keys) == expected && routes["pair"]?.keyboardPairDigest != nil)
    if kind ==
      "key" { #expect(routes["parallel"]?.concurrentKeys == true && routes["parallel"]?.dispatchesRepeat == nil) }
    let signature = try #require(routes["pair"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other", at: .zero).match == .noMatch)
    #expect(session.keyDown(signature, isRepeat: false, bundle: app.bundleIdentifier, at: .milliseconds(1))
      .match == .exact("pair"))
    #expect(session.keyDown(signature, isRepeat: true, bundle: app.bundleIdentifier, at: .milliseconds(2))
      .match != .exact("pair"))
    var recorded: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .originalMenuBar: recorded.append("menu")
        case .text: recorded.append("text")
        case let .keyboardSequence(sequence): recorded.append(sequence.meta.id == "end" ? "end" : "key")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("pair", origin: origin) }
    #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .succeeded)
    #expect(recorded == [kind, "end"])

    var current: NSRunningApplication? = app
    var count = 0
    let moved = ServiceRunner(
      frontmostApplication: { current },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { _ in
        count += 1
        current = nil
      },
      openEditor: {}
    )
    defer { moved.stop() }
    moved.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.workflowFailed) {
      try await moved.run("pair", origin: origin, matchedApplication: app)
    }
    #expect(count == 1)

    guard kind != "text" else { return }

    var posts = 0
    let failed = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      pickOriginalMenuBar: { _, _ in false },
      postKeyboardSequence: { _, _, _ in posts += 1; return false },
      openEditor: {}
    )
    defer { failed.stop() }
    failed.loadConfiguration(approved)
    #expect(try await failed.run("pair", origin: origin, matchedApplication: app) == .noOp)
    #expect(posts == (kind == "key" ? 1 : 0))
  }

  @Test func `global key pairs yield to scoped claims and reject competing global roots`() async throws {
    let key = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"}]}}},\#
    "meta":{"id":"first","name":"Key","enabled":true}}}
    """#
    let trigger = #"{"key":"g","modifiers":["@"]}"#
    let pair = row(
      "pair",
      trigger,
      command: key + "," + key.replacingOccurrences(of: "first", with: "second"),
      options: #""allowRepeat":false,"#
    )
    let draft = try await imported([pair, row("blocked", trigger, options: #""passthrough":true,"#)])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    var global = file.configurations[0].groups[0].workflows.removeFirst()
    global.execution = "serial"
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [global]
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["pair"])
    #expect(route.keyboardPairDigest != nil && route.dispatchesRepeat == nil)
    #expect(!route.matchesScope(scope) && route.matchesScope("org.example.Other"))
    file.configurations[0].groups[0].rule = nil
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["pair"] == nil)

    // A global replacement cannot take the scoped pair's key, even with its own deny list.
    file.configurations[0].groups[1].rule = .init(#"{"allowedBundleIdentifiers":["\#(scope)"]}"#)
    file.configurations[0].groups[0].rule = .init(#"{"disallowedBundleIdentifiers":["\#(scope)"]}"#)
    let replacement = try await imported([row("replacement", trigger, command: key)])
    let replacementFile = try #require(replacement.document.file)
    file.configurations[0].groups[0].workflows = replacementFile.configurations[0].groups[0].workflows
    let routes = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    #expect(routes["pair"]?.matchesScope(scope) == true)
    #expect(routes["replacement"]?.matchesScope(scope) == false)
    #expect(routes["replacement"]?.matchesScope("org.example.Other") == true)
  }

  @Test(arguments: [1, 2, 3], [false, true])
  func `reviewed pairs repeat only the held terminal and reserve unavailable siblings`(
    length: Int,
    remappedControl: Bool
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"start","name":"Menu","enabled":true,"delay":10},\#
    "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Select All"}}]}}
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"l","modifiers":["@"]},\#
    {"key":"→"}]}}},"meta":{"id":"end","name":"Keys","enabled":true}}}
    """#
    let keys = ["g", "a", "b"].prefix(length).map { #"{"key":"\#($0)","modifiers":["^"]}"# }
    func pair(_ id: String, _ path: [String], _ command: String) -> String {
      row(id, path.joined(separator: ","), command: menu + "," + command)
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    }
    let terminal = #"{"key":"d","modifiers":["^"]}"#
    let blocked = Array(keys.dropLast()) + [terminal]
    var rows = [pair("pair", keys, output), pair("submit", blocked, output.replacingOccurrences(of: "→", with: "↩"))]
    if length > 1 { rows.append(pair("standalone", [terminal], output)) }
    let draft = try await imported(rows, bundle: app.bundleIdentifier)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["pair"])
    #expect(routes["submit"] == nil)
    #expect(route.dispatchesRepeat == true)
    #expect((route.claimsSharedPrefix == true) == (length > 1))
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { event in
      if remappedControl, let flags = ModifierRemapInput.control.replacingPressedState(
        in: event.event.flags,
        with: true
      ) {
        event.event.flags = flags
      }
      return true
    }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var actions: [String] = []
    var completed = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      pickOriginalMenuBar: { menu, _ in
        #expect(menu.meta.delay == 10)
        actions.append("menu")
        return true
      },
      postKeyboardSequence: { sequence, _, _ in
        actions += sequence.layoutPlayback?.keys.map(\.label) ?? []
        return true
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        defer { completed += 1 }
        do { _ = try await runner.run(
          id,
          origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
          matchedApplication: target
        ) }
        catch { Issue.record(error) }
      }
    )
    let context = try #require(tap)
    func send(_ code: UInt16, _ flags: UInt64, up: Bool = false, repeating: Bool = false) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: !up))
      event.flags = CGEventFlags(rawValue: flags)
      if remappedControl {
        event.flags = try #require(ModifierRemapInput.control.replacingPressedState(in: event.flags, with: false))
      }
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      #expect(context.deliver(type: event.type, event: event) == nil, "code \(code), up \(up)")
    }
    func prefix() throws {
      for key in route.keys.dropLast() {
        try send(key.code, key.flags)
        try send(key.code, key.flags, up: true)
      }
    }
    if length > 1 {
      let standalone = try #require(routes["standalone"])
      #expect(standalone.guardedIncomingPaths?.first?.count == length)
      try prefix()
      let unavailable = try #require(rules.first { $0.workflowID == "submit" && !$0.isAvailable }?.continuation.last)
      try send(unavailable.keyCode, unavailable.flags)
      try send(unavailable.keyCode, unavailable.flags, up: true)
    }
    try prefix()
    let leaf = try #require(route.keys.last)
    for press in 1 ... 2 {
      try send(leaf.code, leaf.flags, repeating: press == 2)
      if press == 1 { try send(leaf.code, leaf.flags, repeating: true) }
      let deadline = ContinuousClock.now + .seconds(1)
      while completed < press, ContinuousClock.now < deadline { await Task.yield() }
      try #require(actions == Array(repeating: ["menu", "l", "→"], count: press).flatMap(\.self))
    }
    try send(leaf.code, leaf.flags, repeating: true)
    try send(leaf.code, leaf.flags, up: true)
    await Task.yield()
    #expect(completed == 2 && actions.count == 6)
    if let standalone = routes["standalone"]?.keys.first {
      try send(standalone.code, standalone.flags)
      try send(standalone.code, standalone.flags, up: true)
      let deadline = ContinuousClock.now + .seconds(1)
      while completed < 3, ContinuousClock.now < deadline { await Task.yield() }
      #expect(completed == 3 && actions.count == 9)
    }
  }

  @Test(arguments: [false, true])
  func `scoped menu notifies only after a successful selection`(picked: Bool) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Done","enabled":true,"notification":"capsule"},\#
    "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Copy Link"}}]}}
    """#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let draft = try await imported([row("menu", #"{"key":"s","modifiers":["r@"]}"#, command: menu)], bundle: bundle)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    var events: [SavedCommandNotification.Event] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      presentNotification: { _, event in events.append(event); return true },
      pickOriginalMenuBar: { _, _ in picked },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let result = try await runner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(result == (picked ? .succeeded : .noOp))
    #expect(events == (picked ? [.success("Done")] : []))
  }

  @Test(arguments: ["", #""allowRepeat":true,"#, #""allowRepeat":false,"#])
  func `scoped menu dispatches once to the captured application regardless of saved repeat`(
    options: String
  ) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItems":{"name":"Choose","fallbackName":"Select"}}]}}
    """#
    let key = #"{"key":"g","modifiers":["@"]}"#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let fixture = row("menu", key, command: menu, options: options)
    let draft = try await imported([fixture], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["menu"])
    let workflow = try #require(file.configurations.flatMap(\.groups).flatMap(\.workflows).first { $0.id == "menu" })
    #expect(workflow.originalMenuBar != nil)
    #expect(workflow.importedKeyboardRoute == route)
    #expect(route.dispatchesRepeat != true)
    let signature = try #require(route.keys.first?.signature)
    var picks: [(Command.MenuBar, NSRunningApplication)] = []
    let runner = ServiceRunner(
      frontmostApplication: { NSRunningApplication(processIdentifier: app.processIdentifier) },
      hasAccessibility: { true },
      isApplicationRunning: { _ in true },
      pickOriginalMenuBar: { command, target in
        picks.append((command, target))
        return true
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    ) == .succeeded)
    #expect(picks.count == 1)
    picks.removeAll()

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        do {
          #expect(try await runner
            .run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
        catch { Issue.record(error) }
      }, runMatchedMenu: { id, target in
        do {
          #expect(try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target
          ) == .succeeded)
        } catch { Issue.record(error) }
      }
    )

    let context = try #require(tap)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
    event.flags = CGEventFlags(rawValue: signature.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    #expect(context.deliver(type: .keyUp, event: event) != nil)
    // The first menu is pending. Neither a rapid re-press nor its release belongs to the app.
    for _ in 0 ..< 64 {
      event.type = .keyDown
      try #require(context.deliver(type: .keyDown, event: event) == nil)
      event.type = .keyUp
      try #require(context.deliver(type: .keyUp, event: event) == nil)
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while picks.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(picks.count == 1)
    #expect(picks.first?.0.tokens == [.menuItem(name: "File"), .menuItems(name: "Choose", fallbackName: "Select")])
    #expect(picks.first?.1 == app)

    try await Task.sleep(for: .milliseconds(50))
    let otherApp = try #require(NSWorkspace.shared.runningApplications
      .first { $0.processIdentifier != app.processIdentifier && !$0.isTerminated })
    let switchedRunner = ServiceRunner(
      frontmostApplication: { otherApp },
      hasAccessibility: { true },
      pickOriginalMenuBar: { _, _ in
        Issue.record("Picked after app switch"); return true },
      openEditor: {}
    )
    defer { switchedRunner.stop() }
    switchedRunner.loadConfiguration(approved)
    #expect(try await switchedRunner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    ) == .noOp)
    #expect(picks.count == 1)
    let noFrontmostRunner = ServiceRunner(
      frontmostApplication: { nil },
      hasAccessibility: { true },
      pickOriginalMenuBar: { _, _ in
        Issue.record("Picked with no frontmost app"); return true },
      openEditor: {}
    )
    defer { noFrontmostRunner.stop() }
    noFrontmostRunner.loadConfiguration(approved)
    #expect(try await noFrontmostRunner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    ) == .noOp)
    #expect(picks.count == 1)
    let terminatedRunner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      isApplicationRunning: { _ in false },
      pickOriginalMenuBar: { _, _ in
        Issue.record("Picked after process termination"); return true },
      openEditor: {}
    )
    defer { terminatedRunner.stop() }
    terminatedRunner.loadConfiguration(approved)
    #expect(try await terminatedRunner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    ) == .noOp)
    #expect(picks.count == 1)
    #expect(try await runner.run(
      "menu",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    ) == .succeeded)
    #expect(picks.count == 2)
  }

  @Test(arguments: [true, false], [true, false])
  func `reviewed menus preserve passthrough repeat and prefix timing`(repeats: Bool, passthrough: Bool) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let chord = passthrough && !repeats ? #"{"key":"⎋"}"# : #"{"key":"g","modifiers":["r@"]}"#
    let options = (passthrough ? #""passthrough":true,"# : #""holdDuration":0.1,"#) +
      (repeats ? "" : #""allowRepeat":false,"#)
    let draft = try await imported([
      row("exact", chord, command: menu, options: options),
      row("prefix", #"{"key":"b"},{"key":"c"}"#, command: menu, options: #""holdDuration":0.1,"allowRepeat":false,"#),
      row("invalid", #"{"key":"v","modifiers":["@"]}"#, command: menu, options: #""holdDuration":true,"#),
      row(
        "pass",
        #"{"key":"x","modifiers":["@"]}"#,
        command: menu,
        options: #""holdDuration":0.1,"passthrough":true,"#
      ),
      row("numeric", #"{"key":"z","modifiers":["@"]}"#, command: menu, options: #""passthrough":1,"#),
    ], bundle: bundle)
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview)
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["exact", "prefix"])
    let exact = try #require(routes["exact"])
    #expect(exact.menuHoldDuration == (passthrough ? nil : 0.1) && exact.prefixHoldMilliseconds == nil)
    #expect((exact.menuPassthrough == true) == passthrough)
    #expect((exact.dispatchesRepeat == true) == repeats)
    if passthrough {
      var stale = file
      stale.configurations[0].groups[0].workflows[0].importedKeyboardRoute?.menuPassthrough = nil
      #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["exact"] == nil)
    }
    let prefix = try #require(routes["prefix"])
    let delay = try #require(prefix.prefixHoldMilliseconds)
    #expect(delay == Int(0.1 * 1.15 * 1000))
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(exact.keys[0].signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    let root = prefix.keys[0].signature
    if exact.keys[0].code == kVK_Escape {
      #expect(session.keyDown(root, isRepeat: false, bundle: bundle, at: .zero).match == .partial)
      let cancel = session.keyDown(exact.keys[0].signature, isRepeat: false, bundle: bundle, at: .seconds(1))
      #expect(cancel.match == .noMatch && cancel.disposition == .suppress)
    }
    #expect(session.keyDown(root, isRepeat: false, bundle: bundle, at: .zero).match == .partial)
    #expect(session.keyUp(root, at: .milliseconds(delay - 1)).replayTaps == [root])
    #expect(session.keyDown(root, isRepeat: false, bundle: bundle, at: .seconds(1)).match == .partial)
    #expect(session.keyDown(
      prefix.keys[1].signature,
      isRepeat: false,
      bundle: bundle,
      at: .seconds(1) + .milliseconds(delay)
    ).match == .exact("prefix"))

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var picks: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        picks.append(id)
      }
    )
    let context = try #require(tap)
    let key = exact.keys[0]
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    for index in 0 ... 1 {
      event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(index))
      let forwarded = context.deliver(type: .keyDown, event: event)
      if passthrough, index == 0 { #expect(forwarded === event) }
      else { #expect(forwarded == nil) }
      let deadline = ContinuousClock.now + .seconds(2)
      while picks.count <= index, index == 0 || repeats, ContinuousClock.now < deadline { await Task.yield() }
    }
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    let release = context.deliver(type: .keyUp, event: event)
    if passthrough { #expect(release === event) }
    await Task.yield()
    #expect(picks == (repeats ? ["exact", "exact"] : ["exact"]))
  }

  @Test func `retired stage modifier migrates without bypassing original shortcut review`() async throws {
    let staged = open.replacingOccurrences(
      of: #""action":"open""#,
      with: #""action":"open","modifiers":["addToStage"]"#
    )
    let draft = try await imported([
      row("staged", #"{"key":"g","modifiers":["@"]}"#, command: staged),
      row("ordinary", #"{"key":"d","modifiers":["@"]}"#),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let workflows = file.configurations.flatMap(\.groups).flatMap(\.workflows)
    let original = try #require(workflows.first { $0.id == "staged" }?.commands.first?.legacyPayload)
    #expect(!original.source.contains(#""addToStage""#))
    #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["ordinary", "staged"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let key = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["staged"]?.keys.first)
    #expect(session.keyDown(key.signature, isRepeat: false, bundle: scope).match == .exact("staged"))
  }

  @Test func `unsupported or conflicting branch blocks its entire prefix but not unrelated roots`() async throws {
    let branch = space + #",{"key":"d"}"#
    let good = row("valid", branch)
    let independent = row("single", #"{"key":"g","modifiers":["@"]}"#)
    for blocked in [
      row("same", space + #",{"key":"D"}"#), row("terminal", space),
      row("longer", branch + #",{"key":"f"}"#),
      row("hold", space + #",{"key":"h"}"#, options: #""holdDuration":0.3,"#),
      row("leader", space + #",{"key":"h"}"#, options: #""leaderKey":true,"#),
      row("pass", space + #",{"key":"h"}"#, options: #""passthrough":true,"#),
      row("missing", space + #",{"key":"unknown-label"}"#),
      row(
        "script",
        space + #",{"key":"s"}"#,
        command: #"""
        {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo fixture"}},"meta":{"id":"s",\#
        "name":"Script","enabled":true}}}
        """#
      ),
    ] {
      let draft = try await imported([good, blocked, independent])
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
      let file = try #require(approved.file)
      let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
      #expect(Set(routes.keys) == ["single"])
      #expect(file.activationReview().legacyTriggerWorkflows.count == 2)
    }
  }

  @Test(arguments: ["hide", "close"])
  func `disabled original application workflows stay unbound after review`(action: String) async throws {
    let command = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"\#(action)""#)
    let disabled = row("disabled", space, command: command)
      .replacingOccurrences(of: #""id":"disabled""#, with: #""id":"disabled","enabled":false"#)
    let draft = try await imported([disabled])
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    #expect(!workflow.isEnabled && workflow.importedKeyboardRoute == nil)
    #expect(try KeyboardActivation.importedSession(file: file, layout: .current()) == nil)
  }

  @Test(arguments: ["menu", "focus", "resize", "playback"])
  func `repeat rechecks the saved destination scope against fresh focus`(kind: String) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"step","enabled":true,"name":"Focus"}}}
    """#
    let resize = #"""
    {"windowManagementCommand":{"animationDuration":0,"kind":{"increaseSize":{"by":20,"direction":"leading",\#
    "padding":4,"constrainedToScreen":true}},"meta":{"id":"grow","enabled":true,"name":"Grow"}}}
    """#
    let playback = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let command = try #require(["menu": menu, "focus": focus, "resize": resize, "playback": playback][kind])
    let repeatCommand = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat","enabled":true}}}
    """#
    let draft = try await imported([
      row("target", #"{"key":"g","modifiers":["@"]}"#, command: command, options: #""allowRepeat":false,"#),
      row("repeat", #"{"key":".","modifiers":["fn"]}"#, command: repeatCommand, options: #""allowRepeat":false,"#),
    ], bundle: "com.example.Source")
    var file = try #require(draft.document.file)
    var repeatRow = file.configurations[0].groups[0].workflows.removeLast()
    try file.importOriginalKeyboardTriggers(in: "g", layout: .current())
    repeatRow.importedKeyboardRoute = nil
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [repeatRow]
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: .current())
    file.requiresActivationReview = false
    let app = RepeatTestApplication()
    let other = RepeatTestApplication()
    other.bundle = "com.example.Other"
    var current: NSRunningApplication = app
    var effects: [String] = []
    var window: CGWindowID = 0
    var canPost = true
    var duringLookup: () -> Void = {}
    let runner = ServiceRunner(
      frontmostApplication: { current },
      hasAccessibility: { true },
      canPost: { canPost },
      focusedButtonWindow: { target in
        duringLookup()
        return WindowFocusTarget(id: window, pid: target.processIdentifier, launchDate: target.launchDate)
      }, secureInput: { false }, recordAction: { action in
        switch action {
        case .originalMenuBar: effects.append("menu")
        case .originalWindowFocus: effects.append("focus")
        case .management: effects.append("resize")
        case let .keyboardSequence(sequence):
          #expect(sequence == file.configurations[0].groups[0].workflows[0].importedKeyboardRoute?
            .generatedKeyboardSequence)
          effects.append("playback")
        default: Issue.record("Unexpected replay action")
        }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    #expect(try await runner.run(
      "target",
      origin: origin,
      matchedApplication: app,
      matchedWindowID: kind == "resize" ? 42 : nil
    ) == .succeeded)
    current = other
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("repeat", origin: .keyboardTrigger(processIdentifier: other.processIdentifier))
    }
    current = app
    if kind == "resize" {
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      window = 43
      duringLookup = { current = other }
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      current = app
      duringLookup = { [weak runner] in runner?.configurationReloadFailed = true }
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      runner.configurationReloadFailed = false
      duringLookup = {}
    }
    if kind == "playback" {
      canPost = false
      await #expect(throws: ServiceIPC.Failure.accessibilityRequired) { try await runner.run("repeat", origin: origin) }
      canPost = true
    }
    #expect(try await runner
      .run("repeat", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(effects == [kind, kind])
  }

  @Test func `ordinary focus action is routed only after separate approval`() async throws {
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"step","enabled":true,"name":"Focus"}}}
    """#
    let draft = try await imported([row("focus", #"{"key":"g","modifiers":["@"]}"#, command: focus)])
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let pending = try ConfigurationWriter.saveImport(draft, at: location, approveAll: true)
    #expect(pending.file?.requiresActivationReview == true)
    let active = try #require(await ConfigurationWriter.prepareActivationApproval(in: pending).document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let expected = try #require(active.approvedImportedKeyboardRoutes(layout: layout)["focus"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(
      .init(keyCode: expected.keyCode, flags: CGEventFlags.maskCommand.rawValue),
      isRepeat: false,
      bundle: scope
    )
    .match == .noMatch)
    #expect(session.keyDown(expected, isRepeat: false, bundle: scope).match == .exact("focus"))
    #expect(try active.workflowForRun("focus").importedOriginalWindowFocus?.kind == .moveFocusToNextWindowGlobal)
  }

  @Test func `original destination survives import approval match and ordinary dispatch`() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let finder = #"""
    "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
    "path":"/System/Library/CoreServices/Finder.app"},
    """#
    let disabled = #"{"openCommand":{"path":"other://ignored","meta":{"id":"off","name":"Off","enabled":false}}}"#
    for (path, app) in [(directory.path, finder), ("https://example.invalid/a%2Fb?q=x+y#anchor", "")] {
      let command = #"{"openCommand":{\#(app)"path":"\#(path)","meta":{"id":"on","name":"On","enabled":true}}}"#
      let shortcut = #"{"key":"l","modifiers":["~","@"]}"#
      let fixture = row("destination", shortcut, command: disabled + "," + command, options: #""allowRepeat":false,"#)
      let front = try #require(NSWorkspace.shared.frontmostApplication)
      let bundle = try #require(front.bundleIdentifier)
      let draft = try await imported([fixture], bundle: bundle)
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      #expect(draft.requiresSeparateActivationReview)
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
      let file = try #require(approved.file)
      let workflow = try file.workflowForRun("destination")
      #expect(workflow.commands.map(\.isEffectivelyEnabled) == [false, true])
      let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)[workflow.id])
      let key = try #require(route.keys.first?.signature)
      var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
      #expect(session.keyDown(key, isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
      guard case let .exact(id) = session.keyDown(key, isRepeat: false, bundle: bundle).match else {
        Issue.record("Expected scoped open"); return
      }

      var paths: [String] = []
      let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
        guard case let .originalOpen(open) = action else { Issue.record("Wrong open variant"); return }

        #expect(open.application?.path == (app.isEmpty ? nil : "/System/Library/CoreServices/Finder.app"))
        #expect(open.meta.id == "on")
        paths.append(open.path)
      }, openEditor: {})
      defer { runner.stop() }
      runner.loadConfiguration(approved)
      let pid = front.processIdentifier
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
      #expect(paths == [path])
      let collision = try await imported([fixture, row("other", shortcut)])
      #expect(collision.document.file?.hasImportedKeyboardRoutes == false)
    }
  }

  @Test func `global HTTPS sequence yields its shared prefix to scoped workflows`() async throws {
    let front = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(front.bundleIdentifier)
    let path = "https://example.invalid/a%2Fb?q=x+y#anchor"
    let browser = #"""
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"},
    """#
    let open = #"{"openCommand":{\#(browser)"path":"\#(path)","meta":{"id":"on","name":"Open","enabled":true}}}"#
    let first = #"{"key":"l","modifiers":["fn"]}"#
    let global = row("web", first + #",{"key":"j"}"#, command: open)
    let scoped = row("other", first + #",{"key":"p"}"#, options: #""passthrough":true,"#)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Websites","workflows":[\#(global)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]
    """#
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["web"])
    #expect(route.excludedBundleIdentifiers == [scope])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let root = route.keys[0].signature, leaf = route.keys[1].signature
    #expect(session.keyDown(root, isRepeat: false, bundle: scope).disposition == .passThrough)
    #expect(session.keyDown(root, isRepeat: false, bundle: bundle).match == .partial)
    #expect(session.keyDown(leaf, isRepeat: false, bundle: scope).match == .noMatch)
    var paths: [String] = []
    let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
      guard case let .originalOpen(command) = action else { Issue.record("Unexpected action"); return }

      #expect(command.application?.bundleIdentifier == "com.apple.Safari")
      paths.append(command.path)
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    for _ in 0 ..< 2 {
      #expect(session.keyDown(root, isRepeat: false, bundle: bundle).match == .partial)
      session.keyUp()
      guard case let .exact(id) = session.keyDown(leaf, isRepeat: false, bundle: bundle).match else {
        Issue.record("Expected global sequence"); return
      }

      #expect(try await runner
        .run(id, origin: .keyboardTrigger(processIdentifier: front.processIdentifier)) == .succeeded)
      #expect(session.keyDown(leaf, isRepeat: true, bundle: bundle).match == .noMatch)
    }
    #expect(paths == [path, path])
    let competing = row("bridge", first + #",{"key":"k"}"#)
    try Data(source.replacingOccurrences(of: global, with: global + "," + competing).utf8).write(to: url)
    let conflict = try await ConfigurationWriter.prepareLegacyImport(from: url)
    #expect(conflict.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test(arguments: [false, true])
  func `held Slash imports unless another sequence owns its continuation`(incoming: Bool) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let browser = #"""
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"},
    """#
    let destination = #"""
    {"openCommand":{\#(browser)"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}
    """#
    let slash = #"{"key":"/"}"#
    let global = row("global", #"{"key":"l","modifiers":["fn"]},"# + slash, command: destination)
    let scoped = row(
      "held",
      slash + #",{"key":"j"}"#,
      command: destination,
      options: #""allowRepeat":false,"holdDuration":0.2,"#
    )
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(incoming ? global : "")]},\#
    {"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    if incoming {
      #expect(routes["held"] == nil)
      let route = try #require(routes["global"])
      #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: scope, at: .zero).match == .partial)
      #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: scope, at: .milliseconds(10))
        .match == .exact("global"))
    } else {
      let route = try #require(routes["held"])
      let delay = try #require(route.prefixHoldMilliseconds)
      #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: scope, at: .zero).match == .partial)
      #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: scope, at: .milliseconds(delay + 1))
        .match == .exact("held"))
    }
  }

  @Test(arguments: [false, true])
  func `scoped menu pairs coexist with triples on the same root`(overlap: Bool) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Close"},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let root = #"{"key":"z","modifiers":["^"]}"#
    let leaf = #",{"key":"c","modifiers":["^"]}"#
    let middle = overlap ? leaf : #",{"key":"a","modifiers":["^"]}"#
    let draft = try await imported([
      row("pair", root + leaf, command: menu),
      row("triple", root + middle + leaf, command: menu),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let increment = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: increment.document).document
    let file = try #require(approved.file)
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    if overlap {
      #expect(routes.isEmpty)
      return
    }

    let pair = try #require(routes["pair"])
    let triple = try #require(routes["triple"])
    var matcher = KeyboardActivation.MatchingSession(rules: rules)
    func stroke(_ key: ConfigurationFile.ImportedKeyboardRoute.Key, bundle: String? = nil) -> KeyboardTriggers
      .Decision {
      matcher.decide(key.signature, at: .zero, pid: 1, bundleID: bundle ?? scope)
    }
    #expect(stroke(pair.keys[0], bundle: "org.example.Other").match == .noMatch)
    #expect(stroke(pair.keys[0]).match == .partial)
    #expect(stroke(pair.keys[1]).match == .exact("pair"))
    #expect(stroke(triple.keys[0]).match == .partial)
    #expect(stroke(triple.keys[1]).match == .partial)
    #expect(stroke(triple.keys[2]).match == .exact("triple"))
  }

  @Test(arguments: [false, true], [false, true])
  func `held Slash imports only where a reviewed shared prefix reserves Slash`(
    keepPartial: Bool,
    generated: Bool
  ) async throws {
    let app = try #require(NSWorkspace.shared.runningApplications
      .first { $0.activationPolicy == .regular && $0.bundleIdentifier != nil })
    let scope = try #require(app.bundleIdentifier)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = #"{"openCommand":{"path":"\#(directory.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let url = #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#
    let slash = #"{"key":"/"}"#
    let sibling = row("folder", space + #",{"key":"f"},{"key":"a"}"#, command: folder)
    let blocked = row("blocked", space + "," + slash + #",{"key":"a"}"#, command: #"{"futureCommand":{}}"#)
    let options = #""allowRepeat":false,"holdDuration":0.2,"# + (keepPartial ? #""keepLastPartialMatch":true,"# : "")
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"t","modifiers":["$",\#
    "@"]}]}}},"meta":{"id":"send","name":"Send","enabled":true}}}
    """#
    let held = row("held", slash + #",{"key":"j"}"#, command: generated ? output : url, options: options)
    let excluded = generated ? "," + row("local", space + #",{"key":"d"}"#, command: #"{"futureCommand":{}}"#) : ""
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(sibling),\#(blocked)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(held)\#(excluded)]}]}]
    """#
    let path = directory.appending(path: "source.json")
    try Data(source.utf8).write(to: path)
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: path).document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["held"] == nil)
    try file.importOriginalKeyboardTriggers(in: "s", layout: layout)
    let before = file
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    // Reviewing the owner must not silently opt in a previously blocked sibling group.
    #expect(file.configurations[0].groups[1].workflows[0].importedKeyboardRoute == nil)
    let groups = await file.newlyAvailableKeyboardGroups(since: before, layout: layout)
    #expect(groups.triggers == (generated && !keepPartial ? [] : ["Scoped"]))
    #expect(groups.scripts.isEmpty)
    try file.importOriginalKeyboardTriggers(in: "s", layout: layout)
    #expect(await file.newlyAvailableKeyboardGroups(since: before, layout: layout).triggers.isEmpty)
    let approval = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
    file = try #require(approval.document.file)
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    if generated, !keepPartial {
      #expect(routes["held"] == nil)
      return
    }
    let route = try #require(routes["held"])
    if generated {
      #expect(route.generatedKeyboardSequence?.layoutPlayback?.keys == [.init(
        label: "t",
        modifiers: [.shift, .command]
      )])
    }
    let preceding = try #require(generated ? route.guardedPrecedingKeys?.first : route.requiredSharedPrecedingKey)
    #expect(preceding == routes["folder"]?.keys.first)
    let key = route.keys[0].signature
    let shared = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(shared.reservesContinuation(
      preceding.signature,
      followedBy: key,
      bundle: scope,
      canRunWorkflow: { $0 == "folder" }
    ) == !generated)
    #expect(!shared.reservesContinuation(
      preceding.signature,
      followedBy: key,
      bundle: scope,
      canRunWorkflow: { _ in false }
    ))
    var standalone = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(standalone.keyDown(key, isRepeat: false, bundle: "org.example.Other", at: .zero).match == .noMatch)
    #expect(standalone.keyDown(key, isRepeat: false, bundle: scope, at: .zero).match == .partial)
    let delay = try #require(route.prefixHoldMilliseconds)
    let leaf = route.keys[1].signature
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 1))
      .match == .exact("held"))
    _ = standalone.keyUp(leaf, at: .milliseconds(delay + 2))
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 3))
      .match == .exact("held"))
    if generated {
      _ = standalone.keyUp(leaf, at: .milliseconds(delay + 3))
      #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 4))
        .match == .exact("held"))
      var calls = 0
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        canPost: { true },
        recordAction: { action in
          guard case let .keyboardSequence(sequence) = action else { Issue.record("Unexpected action"); return }

          #expect(sequence == route.generatedKeyboardSequence)
          calls += 1
        },
        openEditor: { Issue.record("Unexpected editor") }
      )
      defer { runner.stop() }
      runner.loadConfiguration(approval.document)
      #expect(try await runner
        .run("held", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
      #expect(calls == 1)
    }
    _ = standalone.keyUp(key, at: .milliseconds(delay + 4))
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 5)).match == .noMatch)

    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["held"] == nil)
  }

  @Test(arguments: [false, true])
  func `only the last exact global menu claimant can run`(unsupportedWinner: Bool) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let keys = #"{"key":"m","modifiers":["$","~","@"]}"#
    let draft = try await imported([
      row("earlier", keys, command: menu),
      row("later", keys, command: menu, options: unsupportedWinner ? #""passthrough":true,"# : ""),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let increment = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      $0.configurations[0].groups[0].rule = nil
      for index in $0.configurations[0].groups[0].workflows.indices {
        $0.configurations[0].groups[0].workflows[index].importedKeyboardRoute = nil
      }
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: increment.document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == (unsupportedWinner ? [] : ["later"]))
    if unsupportedWinner { return }

    let route = try #require(routes["later"])
    #expect(route.allowedBundles.isEmpty && route.excludedBundleIdentifiers == nil)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let chord = route.keys[0].signature
    #expect(session.keyDown(chord, isRepeat: false, bundle: scope).match == .exact("later"))
    #expect(session.keyDown(chord, isRepeat: true, bundle: scope).match != .exact("later"))
  }

  @Test(arguments: [false, true], [false, true])
  func `a workspace chord only reserves exact actions with its required modifiers`(
    includesFn: Bool,
    staticText: Bool
  ) async throws {
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Continue"},\#
    "tokens":[{"menuItem":{"name":"Debug"}},{"menuItem":{"name":"Continue"}}]}}
    """#
    let text = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],\#
    "value":"Fixture"}],"meta":{"id":"click","enabled":true,"name":"Click"}}}
    """#
    let workspace = #"""
    {"bundledCommand":{"kind":{"workspace":{"command":{"id":"workspace","applications":[],\#
    "appToggleModifiers":["r$"],"hideOtherApps":false}}},"meta":{"id":"workspace-command","name":"Workspace",\#
    "enabled":true}}}
    """#
    let workspaceKeys = #"{"key":"4","modifiers":["fn"]}"#
    let menuKeys = includesFn ? #"{"key":"4","modifiers":["r$","fn"]}"# : #"{"key":"4","modifiers":["r$","r@"]}"#
    let draft = try await imported([
      row("workspace", workspaceKeys, command: workspace),
      row("earlier", menuKeys, command: menu),
      row("winner", menuKeys, command: staticText ? text : menu)
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let edit = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == (includesFn ? [] : ["winner"]))
    if includesFn { return }

    let signature = try #require(routes["winner"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(signature, isRepeat: false, bundle: scope).match == .exact("winner"))
  }

  @Test func `menu chord is withheld when it also completes a global sequence`() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let browser = #"""
    "application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"},
    """#
    let destination = #"""
    {"openCommand":{\#(browser)"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}
    """#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let leaf = #"{"key":"j"}"#
    let global = row("web", #"{"key":"l","modifiers":["fn"]},"# + leaf, command: destination)
    let scoped = row("menu", leaf, command: menu)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Websites","workflows":[\#(global)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: draft)
    let file = try #require(approval.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["menu"] == nil)
    let web = try #require(routes["web"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(web.keys[1].signature, isRepeat: false, bundle: scope).match == .noMatch)
    session.keyUp()
    #expect(session.keyDown(web.keys[0].signature, isRepeat: false, bundle: scope).match == .partial)
    #expect(session.keyDown(web.keys[1].signature, isRepeat: false, bundle: scope).match == .exact("web"))
  }

  func sharedLeaderDocument(bundle: String, dir: URL) async throws -> ConfigurationDocument {
    let folder = #"{"openCommand":{"path":"\#(dir.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let owner = row("owner", space + #",{"key":"c"},{"key":"b"}"#, command: folder)
    let leaf = row("leaf", space + #",{"key":"c"},{"key":"d"}"#, command: menu)
    let local = row("local", space + #",{"key":"e"}"#, command: menu)
    let conflict = row("conflict", space + #",{"key":"c"}"#, command: menu)
    let leader = row(
      "leader",
      #"{"key":"c"},{"key":"f"}"#,
      command: #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#,
      options: #""leaderKey":true,"allowRepeat":false,"#
    )
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(owner),\#(leaf)]},{"id":"s",\#
    "name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[\#(local),\#(leader)]},\#
    {"id":"o","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[\#(conflict)]}]}]
    """#
    let url = dir.appending(path: "source.json")
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    #expect(draft.file?.hasImportedKeyboardRoutes == false)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let edited = try await ConfigurationWriter.prepareEdit(in: draft) {
      try $0.importOriginalKeyboardTriggers(in: "s", layout: layout)
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
      try $0.importOriginalKeyboardTriggers(in: "s", layout: layout)
    }
    return try await ConfigurationWriter.prepareActivationApproval(in: edited.document).document
  }

  @Test func `a global menu completes an owned sequence but cannot arm it`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let approved = try await sharedLeaderDocument(bundle: bundle, dir: dir)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["leaf"])
    #expect(routes["leader"]?.leaderKey == true)
    #expect(route.sharedMenuLeaf == true && route.dispatchesRepeat == true)
    #expect(route.matchesScope(bundle))
    #expect(!route.matchesScope("org.example.Other"))
    var previous = try #require(approved.file)
    var narrow = route
    narrow.excludedBundleIdentifiers = [bundle, "org.example.Other"].sorted()
    previous.configurations[0].groups[0].workflows[1].importedKeyboardRoute = narrow
    #expect(previous.approvedImportedKeyboardRoutes(layout: layout)["leaf"] == narrow)
    try previous.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(previous.requiresActivationReview)
    #expect(previous.configurations[0].groups[0].workflows[1].importedKeyboardRoute == route)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    let root = route.keys[0].signature
    #expect(session
      .receiveDecision(root, at: .zero, frontmostBundleIdentifier: bundle, canRunWorkflow: { $0 == "leaf" })
      .disposition == .passThrough)
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: "org.example.Other")
      .disposition == .passThrough)
    let localKey = try #require(routes["local"]?.keys.last?.signature)
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    #expect(session.receiveDecision(localKey, at: .zero, frontmostBundleIdentifier: bundle).match == .exact("local"))
    for key in route.keys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    }
    #expect(session.receiveDecision(
      route.keys[2].signature,
      at: .zero,
      frontmostBundleIdentifier: bundle,
      canRunWorkflow: { $0 != "leaf" }
    ).match == .unavailable)
    let folderKeys = try #require(routes["owner"]?.keys)
    for key in folderKeys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    }
    #expect(session.receiveDecision(folderKeys[2].signature, at: .zero, frontmostBundleIdentifier: bundle)
      .match == .unavailable)
    for key in route.keys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: "org.example.Global")
        .match == .partial)
    }
    #expect(session.receiveDecision(route.keys[2].signature, at: .zero, frontmostBundleIdentifier: "org.example.Global")
      .match == .exact("leaf"))

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var picks: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        picks.append(id)
      }
    )
    let context = try #require(tap)
    for (index, key) in route.keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      for press in 0 ... (index == 2 ? 1 : 0) {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(press))
        #expect(context.deliver(type: .keyDown, event: event) == nil)
        if index == 2 {
          let deadline = ContinuousClock.now + .seconds(2)
          while picks.count <= press, ContinuousClock.now < deadline { await Task.yield() }
        }
      }
      event.type = .keyUp
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      #expect(context.deliver(type: .keyUp, event: event) == nil)
    }
    #expect(picks == ["leaf", "leaf"])
  }

  func playbackKeyboard(
    _ app: NSRunningApplication,
    post: @escaping (CGEvent) -> Void = { _ in Issue.record("Unexpected keyboard output") },
    buttonWindow: @escaping (pid_t) -> CGWindowID? = { _ in nil },
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
        )
      },
      frontmost: { app },
      canPost: { true },
      hasAccess: { true },
      secureInput: { false },
      frontWindow: buttonWindow,
      postReplay: { _, _ in Issue.record("Unexpected replay") },
      postPlaybackEvent: { event, _, _ in post(event) }
    )
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }

  @Test(arguments: ["success", "incoming", "timed", "submit", "noRepeat"])
  func `double modified chord plays edges only inside the global replacement exclusion`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let key = #"{"key":"f","modifiers":["~"]}"#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == "submit" ? "↩" : "a")","modifiers":["$","@"]}]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let replacement = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"b"}]}}},\#
    "meta":{"id":"replace","enabled":true,"name":"Global"}}}
    """#
    let once = #""allowRepeat":false,"#
    let options = scenario == "timed" ? #""holdDuration":0.05,"# : scenario == "noRepeat" ? once : ""
    var rows = [row("double", key + "," + key, command: output, options: options)]
    if scenario == "incoming" { rows.append(row("incoming", space + "," + key, command: #"{"futureCommand":{}}"#)) }
    rows.append(row("single", key, command: replacement, options: once))
    let draft = try await imported(rows, bundle: bundle)
    var file = try #require(draft.document.file)
    var single = file.configurations[0].groups[0].workflows.removeLast()
    single.importedKeyboardRoute = nil
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [single]
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["single"]?.excludedBundleIdentifiers == [bundle])
    guard scenario == "success" else {
      #expect(routes["double"] == nil)
      return
    }

    let route = try #require(routes["double"])
    #expect(route.usesPlaybackEdges && route.claimsSharedPrefix == true && route.allowedBundles == [bundle])
    var posted: [CGEvent] = []
    let (keyboard, tap) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued action") }
    )
    for (index, stroke) in route.keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
      event.flags = .init(rawValue: stroke.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
      if index == 0 { #expect(posted.isEmpty) }
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyUp])
    #expect(posted.allSatisfy { $0.flags.contains([.maskShift, .maskCommand]) })
    file.configurations[0].groups[1].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["double"] == nil)
  }

  @Test(
    arguments: [false, true],
    ["success", "changed", "missing", "reserved", "keyboard", "duplicate", "timed", "repeat", "static"]
  )
  func `scoped Fn button sequences pin the first window and never repeat`(double: Bool, scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let root = double ? #"{"key":"⇥","modifiers":["fn"]}"# : space
    let leaf = double ? root : #"{"key":"c"}"#
    let reserved = #"{"key":"p"}"#
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"\#(scenario == "static" ? "staticText" : "button")",\#
    "compare":{"equals":{}},"properties":["title"],"value":"Fixture"}],"meta":{"id":"press","name":"",\#
    "enabled":true}}}
    """#
    let web = #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#
    var rows = [
      row("button", root + "," + leaf, command: button, options: scenario == "repeat" ? #""allowRepeat":true,"# : ""),
      row(
        "blocked",
        root + "," + (scenario == "duplicate" ? leaf : reserved + (double ? #",{"key":"r"}"# : "")),
        command: #"{"futureCommand":{}}"#,
        options: scenario == "timed" ? #""holdDuration":0.05,"# : ""
      ),
    ]
    if double {
      for id in ["web", "bridge"] { rows.append(row(id, root + #",{"key":"j"}"#, command: web)) }
    }
    let draft = try await imported(rows, bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    if double {
      let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
      file.configurations[0].groups[0].workflows.removeLast(2)
      file.configurations[0].groups.append(.init(
        id: "global",
        name: "Global",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: globals
      ))
    }
    #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if ["duplicate", "timed", "repeat", "static"].contains(scenario) {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["button"])
    #expect(routes.count == 1 && route.reviewedButton != nil && route.claimsSharedPrefix == true && route
      .dispatchesRepeat == nil)
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation)
    var window: CGWindowID? = scenario == "missing" ? nil : 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runWindow: { id, target, captured in
        #expect(target == app && captured == 42)
        delivered.append(id)
      }
    )
    func stroke(_ key: KeyboardTriggers.Signature, second: Bool) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.keyCode, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      if second, scenario == "keyboard" { event.setIntegerValueField(.keyboardEventKeyboardType, value: 99) }
      let consumed = scenario != "missing"
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == consumed)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == consumed)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      event.type = .keyUp
      #expect((tap.deliver(type: .keyUp, event: event) == nil) == consumed)
    }
    try stroke(route.keys[0].signature, second: false)
    if scenario == "changed" { window = 43 }
    for key in scenario == "reserved" ? blocked : [route.keys[1].signature] { try stroke(key, second: true) }
    let deadline = ContinuousClock.now + .seconds(1)
    while scenario == "success", delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    await Task.yield()
    #expect(delivered == (scenario == "success" ? ["button"] : []))
  }

  @Test(arguments: ["grow", "shrink", "clamp", "focus", "stale", "duplicate", "serial", "mixed", "animated", "unknown"])
  func `concurrent resize places four reviewed edges in one frame`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let edges = ["top", "bottom", "trailing", scenario == "duplicate" ? "top" : "leading"]
    let rows = edges.enumerated().map { index, edge in
      let shrink = scenario == "shrink" || (scenario == "mixed" && index == 3)
      let kind = shrink ? "decreaseSize" : "increaseSize"
      let padding = shrink ? "" : scenario == "unknown" ? #""padding":8,"future":true,"# : #""padding":8,"#
      return #"""
      {"windowManagementCommand":{"animationDuration":\#(scenario == "animated" ? 1 : 0),\#
      "kind":{"\#(kind)":{\#(padding)"by":\#(10 + index),"direction":"\#(edge)","constrainedToScreen":true}},\#
      "meta":{"id":"r\#(index)","enabled":true,"name":"Resize"}}}
      """#
    }
    let source = row(
      "resize",
      #"{"key":"u","modifiers":["@","fn"]}"#,
      command: rows.joined(separator: ","),
      options: scenario == "shrink" ? #""allowRepeat":false,"# : ""
    )
    .replacingOccurrences(
      of: #""name":"Open""#,
      with: #""name":"Open","execution":"\#(scenario == "serial" ? "serial" : "concurrent")""#
    )
    let repeatCommand = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat","enabled":true}}}
    """#
    let draft = try await imported([source], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    if ["duplicate", "serial", "animated", "mixed", "unknown"].contains(scenario) {
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return
    }
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["resize"])
    #expect((route.dispatchesRepeat == true) == (scenario != "shrink"))
    let commands = try [#require(route.reviewedResize)] + (route.remainingResizes ?? [])
    #expect(commands.map(\.meta.id) == ["r0", "r1", "r2", "r3"])
    if scenario == "stale" {
      file.configurations[0].groups[0].workflows[0].commands.swapAt(2, 3)
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return
    }
    let repeatDraft = try await imported([row(
      "repeat",
      #"{"key":".","modifiers":["fn"]}"#,
      command: repeatCommand,
      options: #""allowRepeat":false,"#
    )])
    var repeatRow = try #require(repeatDraft.document.file?.configurations[0].groups[0].workflows.first)
    repeatRow.importedKeyboardRoute = nil
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [repeatRow]
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    var calls = 0
    var focused = true
    var secure = false
    let runner = ServiceRunner(
      frontmostApplication: { focused ? app : nil },
      hasAccessibility: { true },
      focusedButtonWindow: { target in
        WindowFocusTarget(id: 43, pid: target.processIdentifier, launchDate: target.launchDate)
      },
      resizeChain: { kinds, target, id in
        #expect(target == app && id == (calls == 0 ? 42 : 43))
        #expect(kinds == commands.map(\.kind))
        calls += 1
        if scenario == "focus" { focused = false }
        return scenario != "clamp"
      },
      secureInput: { secure },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("resize", origin: origin, matchedApplication: app)
    }
    if scenario == "clamp" || scenario == "focus" {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.run("resize", origin: origin, matchedApplication: app, matchedWindowID: 42)
      }
    } else {
      #expect(try await runner
        .run("resize", origin: origin, matchedApplication: app, matchedWindowID: 42) == .succeeded)
      secure = true
      #expect(try await runner.run("repeat", origin: origin) == .noOp)
      #expect(calls == 1)
      secure = false
      #expect(try await runner.run("repeat", origin: origin) == .succeeded)
      #expect(calls == 2)
      return
    }
    #expect(calls == 1)
  }

  private final class UndatedApp: NSRunningApplication, @unchecked Sendable {
    override var processIdentifier: pid_t { 42 }
    override var bundleIdentifier: String? { "org.example.Undated" }
    override var isTerminated: Bool { false }
    override var launchDate: Date? { nil }
    override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
  }

  @Test(arguments: [true, false], [true, false])
  func `held edge resizing pins the window and stops on release`(repeats: Bool, undated: Bool) async throws {
    #expect(ServiceWindowCommands.originalShrinkEdge(.bottom) == .top)
    #expect(ServiceWindowCommands.originalShrinkEdge(.top) == .bottom)
    #expect(ServiceWindowCommands.originalShrinkEdge(.leading) == .leading)
    let app = try undated ? UndatedApp() : injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let command = #"""
    {"windowManagementCommand":{"animationDuration":0,"kind":{"increaseSize":{"by":20,"direction":"leading",\#
    "padding":4,"constrainedToScreen":true}},"meta":{"id":"grow","enabled":true,"name":"Grow"}}}
    """#
    let options = repeats ? "" : #""allowRepeat":false,"#
    let draft = try await imported(
      [row("grow", #"{"key":"u","modifiers":["$","fn"]}"#, command: command, options: options)],
      bundle: app.bundleIdentifier
    )
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let key = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["grow"]?.keys.first)
    var window: CGWindowID = 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    var sent: [Command.WindowManagement.Kind] = []
    var completed = 0
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, recordAction: { action in
      guard case let .management(kind) = action else { Issue.record("Unexpected action"); return }

      sent.append(kind)
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("grow", origin: origin, matchedApplication: app)
    }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing window") },
      runWindow: { id, target, value in
        #expect(value == 42)
        defer { completed += 1 }
        do { _ = try await runner.run(
          id,
          origin: origin,
          matchedApplication: target,
          matchedWindowID: value
        ) }
        catch { Issue.record(error) }
      }
    )
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    for index in 0 ... 1 {
      event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(index))
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      window = 43
      if index == 1, !repeats { break }
      let deadline = ContinuousClock.now + .seconds(1)
      while completed <= index, ContinuousClock.now < deadline { await Task.yield() }
      await Task.yield()
    }
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    #expect(tap.deliver(type: .keyUp, event: event) == nil)
    event.type = .keyDown
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    _ = tap.deliver(type: .keyDown, event: event)
    await Task.yield()
    #expect(sent == Array(
      repeating: .increaseSize(by: 20, direction: .leading, padding: 4, constrainedToScreen: true),
      count: repeats ? 2 : 1
    ))
  }

  @Test(arguments: ["isolated", "repeat", "duplicate", "timed", "archive", "unreviewed"])
  func `scoped shell ownership never grants access to dormant global leaves`(_ scenario: String) async throws {
    let root = #"{"key":"⎋","modifiers":["fn"]},"#
    let leaf = #"{"key":"x","modifiers":["fn"]}"#
    let shell = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"fixture only"}},"meta":{"id":"s",\#
    "enabled":true,"name":"Shell"}}}
    """#
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"sample","mode":"Instant","actions":[],"meta":{"id":"t",\#
    "name":"","enabled":true}}}}}}
    """#
    let options = scenario == "repeat" ? #""allowRepeat":true,"# : scenario == "timed" ? #""holdDuration":0.1,"# : ""
    let draft = try await imported([
      row("script", root + leaf, command: shell, options: options)
        .replacingOccurrences(of: #""commands":"#, with: #""execution":"concurrent","commands":"#),
      row(
        "text",
        root + (scenario == "duplicate" ? leaf : #"{"key":"i","modifiers":["fn"]}"#),
        command: text,
        options: #""allowRepeat":false,"#
      ),
    ])
    var file = try #require(draft.document.file)
    let global = file.configurations[0].groups[0].workflows.removeLast()
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [global]
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = scenario == "unreviewed"
    if scenario == "archive" { file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = nil }
    let candidate = file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["script"]
    guard scenario == "isolated" else {
      #expect(candidate == nil)
      return
    }

    var rules: [KeyboardTriggers.Rule] = []
    let ordinary = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let sibling = try #require(ordinary["text"]?.keys.last?.signature)
    let route = try #require(candidate)
    #expect(route.isolatedShellContinuations?.map(\.signature) == [sibling])
    let keys = route.keys.map(\.signature)
    for granted in [false, true] {
      let reservation = try #require(rules.first { $0.workflowID == "script" })
      let matcher = KeyboardTriggers.Matcher(rules: rules + (granted ? route.isolatedShellRules(for: reservation) : []))
      var session = KeyboardTriggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
      func send(_ index: Int, _ app: String) -> KeyboardTriggers.SequenceMatch {
        session.receive(keys[index], at: .zero, frontmostBundleIdentifier: app)
      }
      #expect(send(0, scope) == (granted ? .partial : .noMatch))
      #expect(send(1, scope) == (granted ? .exact("script") : .noMatch))
      #expect(send(0, scope) == (granted ? .partial : .noMatch))
      #expect(session
        .receive(sibling, at: .zero, frontmostBundleIdentifier: scope) == (granted ? .unavailable : .noMatch))
      #expect(send(0, "other") == .partial)
      #expect(session.receive(sibling, at: .zero, frontmostBundleIdentifier: "other") == .exact("text"))
      #expect(send(0, scope) == (granted ? .partial : .noMatch))
      #expect(send(1, "other") == .noMatch)
    }
  }

  @Test(arguments: ["reserved", "timed", "repeat", "duplicate", "disabled"])
  func `scoped shell review requires an independently reviewed untimed owner`(scenario: String) async throws {
    let root = #"{"key":"⇥","modifiers":["fn"]}"#
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},"properties":["title"],\#
    "value":"Fixture"}],"meta":{"id":"press","name":"","enabled":true}}}
    """#
    let shell = #"""
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"fixture only"}},"meta":{"id":"s","enabled":true,\#
    "name":"Shell"}}}
    """#
    let branch = scenario == "duplicate" ? root : #"{"key":"p"}"#
    let options = scenario == "timed" ? #""holdDuration":0.05,"# : scenario == "repeat" ? #""allowRepeat":true,"# : ""
    let draft = try await imported([
      row("owner", root + "," + root, command: button),
      row("script", root + "," + branch + #",{"key":"r"}"#, command: shell, options: options)
        .replacingOccurrences(of: #""commands":"#, with: #""execution":"concurrent","commands":"#),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    func candidate() -> ConfigurationFile.ImportedKeyboardRoute? {
      file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["script"]
    }
    #expect(candidate() == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file = try #require(try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document.file)
    if scenario == "disabled" { file.configurations[0].groups[0].workflows[0].isEnabled = false }
    if scenario == "reserved" {
      let route = try #require(candidate())
      #expect(route.allowedBundles == [scope] && route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
      var rules: [KeyboardTriggers.Rule] = []
      let ordinary = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      #expect(ordinary["script"] == nil)
      let index = try #require(rules.firstIndex { $0.workflowID == "script" })
      #expect(!rules[index].isAvailable)
      rules[index] = KeyboardActivation.sharedShellRule(rules[index], binding: route)
      #expect(!rules[index].allowRepeat && rules[index].requiresOwnedPrefix)
      for (bundle, owner, script) in [
        (scope, true, true),
        (scope, false, true),
        (scope, true, false),
        ("other", true, true)
      ] {
        var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
        let matches = route.keys.map { key in
          session
            .receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle) {
              $0 == "owner" ? owner : script }.match
        }
        if !owner || bundle != scope { #expect(matches == [.noMatch, .noMatch, .noMatch]) }
        else { #expect(matches == [.partial, .partial, script ? .exact("script") : .unavailable]) }
      }
    } else { #expect(candidate() == nil) }
  }

  @Test(arguments: ["duplicate", "different", "timed"])
  func `scoped button does not fire on a global continuation`(_ scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
    "properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let stroke = #"{"key":"g","modifiers":["^"]}"#
    let path = #"{"key":"⇥","modifiers":["^"]},"# + stroke
    let draft = try await imported([
      row("button", stroke, command: button),
      row("first", path),
      row(
        "second",
        scenario == "different" ? path.replacingOccurrences(of: "⇥", with: "j") : path,
        options: scenario == "timed" ? #""holdDuration":0.1,"# : ""
      ),
    ], bundle: #require(app.bundleIdentifier))
    var file = try #require(draft.document.file)
    let global = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: global
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["button"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["button"]
    guard scenario == "duplicate" else {
      #expect(route == nil)
      return
    }

    let keys = try #require(route?.guardedIncomingPaths?.first)
    try #require(keys.count == 2)
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runWindow: { id, _, _ in captured.append(id) }
    )
    for (index, key) in (keys + [keys[1]]).enumerated() {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect((tap.deliver(type: event.type, event: event) == nil) == (index == 2))
      }
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(captured == ["button"])
  }

  @Test(arguments: ["focus", "next"])
  func `another shortcut interrupts a stalled static text search without waiting`(_ next: String) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let text = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"staticText","compare":{"equals":{}},"properties":["value"],\#
    "value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let draft = try await imported([
      row("search", #"{"key":"t","modifiers":["r@"]}"#, command: text),
      row("next", #"{"key":"b","modifiers":["r@"]}"#, command: text),
    ], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    let focus = #"""
    {"id":"step","name":"Focus","content":{"windowFocus":{"_0":{"kind":"moveFocusToNextWindowOnLeft",\#
    "meta":{"id":"step","enabled":true,"name":"Focus"}}}}}
    """#
    let other = try await imported(
      [row("focus", #"{"key":"h","modifiers":["fn"]}"#, options: #""allowRepeat":false,"#)],
      groupID: "global"
    )
    var group = try #require(other.document.file?.configurations[0].groups[0])
    group.workflows[0].commands = try [JSONDecoder().decode(
      ConfigurationDocument.CommandRow.self,
      from: Data(focus.utf8)
    )]
    group.rule = nil
    file.configurations[0].groups.append(group)
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["global"]
    await file.migrateLegacyKeyboardTriggers()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded())).document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["focus", "search", "next"])
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var trace: [String] = []
    var blocked: CheckedContinuation<Void, Never>?
    defer { blocked?.resume() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in trace.append(id) },
      runWindow: { id, _, _ in
        trace.append(id)
        guard id == "search" else { return }

        await withCheckedContinuation { blocked = $0 }
        trace.append(Task.isCancelled ? "cancelled" : "stale effect")
      }
    )
    func press(_ id: String) throws {
      let key = try #require(routes[id]?.keys.first)
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let result = tap.deliver(type: event.type, event: event)
        if down { #expect(result == nil) }
      }
    }
    try press("search")
    let deadline = ContinuousClock.now + .seconds(1)
    while trace.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    try press(next)
    while trace.count < 2, ContinuousClock.now < deadline { await Task.yield() }
    #expect(trace == ["search", next])
    blocked?.resume()
    blocked = nil
    while trace.count < 3, ContinuousClock.now < deadline { await Task.yield() }
    #expect(trace == ["search", next, "cancelled"])
  }

  @Test func `scoped button captures the original window once and requires explicit review`() async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
    "properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let draft = try await imported([
      row(
        "button",
        #"{"key":"i","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "menuButton").replacingOccurrences(
          of: "description",
          with: "identifier"
        )
      ),
      row(
        "wildcard",
        #"{"key":"b","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "*")
      ),
      row(
        "radio",
        #"{"key":"r","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "radioButton")
      ),
      row(
        "static",
        #"{"key":"t","modifiers":["r@"]}"#,
        command: button.replacingOccurrences(of: "button", with: "staticText").replacingOccurrences(
          of: "description",
          with: "value"
        )
      ),
      row("bare", #"{"key":"c"}"#, command: button),
    ], bundle: bundle)
    #expect(draft.document.file?.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["button", "wildcard", "radio", "static"])
    #expect(routes["static"]?.reviewedButton?.role == .staticText)
    #expect(routes["wildcard"]?.reviewedButton?.role == .wildcard)
    #expect(routes["radio"]?.reviewedButton?.role == .radioButton)
    let key = try #require(routes["button"]?.keys.first)
    file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(button.replacingOccurrences(
      of: "Fixture",
      with: "Changed"
    ))
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["button"] == nil)
    var window: CGWindowID? = 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [CGWindowID] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing window") },
      runWindow: { id, target, value in
        #expect(id == "button" && target == app)
        captured.append(value)
      }
    )
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    // Re-press before the first window operation gets a chance to finish.
    for _ in 0 ..< 3 {
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
      let plain = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      plain.flags = .maskNonCoalesced
      plain.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: plain) != nil)
      plain.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: plain) != nil)
      event.type = .keyDown
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
    }
    window = nil
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    let deadline = ContinuousClock.now + .seconds(2)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(captured == [42])
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    event.type = .keyUp
    _ = tap.deliver(type: .keyUp, event: event)
    event.type = .keyDown
    #expect(tap.deliver(type: .keyDown, event: event) != nil)
  }

  @Test(
    arguments: [false, true],
    [
      "capsule",
      "bezel",
      "commandPanel",
      "unknown",
      "repeat",
      "submit",
      "later",
      "disabled",
      "stale",
      "zero",
      "reviewed"
    ]
  )
  func `notified playback requires the last scoped claim and one reviewed press`(
    opaque: Bool,
    scenario: String
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let notification = ["capsule", "bezel", "commandPanel", "unknown"].contains(scenario) ? scenario : "capsule"
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["^"]},\#
    {"key":"\#(scenario == "submit" ? "↩" : "b")"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback",\#
    "notification":"\#(notification)"}}}
    """#
    let key = #"{"key":"g","modifiers":["@"]}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","enabled":true,"name":"Choose"},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let savedOutput = scenario == "zero" ? output
      .replacingOccurrences(of: "iterations\":1", with: "iterations\":0") : output
    let play = row("play", key, command: savedOutput, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#)
    let other = row("other", key, command: menu)
    let draft = try await imported(scenario == "later" ? [play, other] : [other, play], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    let index = scenario == "later" ? 0 : 1
    #expect(file.configurations[0].groups[0].workflows[index].importedKeyboardRoute == nil)
    if opaque {
      let saved = #"""
      {"id":"keys","kind":"keyboardCommand","name":"Playback","isEnabled":true,"content":{"unsupported":{}}}
      """#
      var archived = try JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(saved.utf8))
      archived.legacyPayload = .init(savedOutput)
      file.configurations[0].groups[0].workflows[index].commands = [archived]
    }
    if scenario == "reviewed" {
      let earlier = try await imported([other], bundle: app.bundleIdentifier)
      let marker = try #require(earlier.document.file?.configurations[0].groups[0].workflows[0].importedKeyboardRoute)
      file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = marker
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    if scenario == "disabled" {
      try file.setCommandEnabled(
        false,
        commandID: "keys",
        at: .init(configurationID: "c", groupID: "g", workflowID: "play")
      )
    } else if scenario == "stale" {
      file.configurations[0].groups[0].workflows[index].commands[0].legacyPayload = .init(output.replacingOccurrences(
        of: "Playback",
        with: "Changed"
      ))
    }
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    guard ["capsule", "bezel", "commandPanel"].contains(scenario) else {
      #expect(routes["play"] == nil)
      return
    }

    let sequence = try #require(routes["play"]?.generatedKeyboardSequence)
    #expect(routes["other"] == nil && sequence.meta.notification?.rawValue == notification)
    #expect(file.activationReview().keyboardOnlyWorkflows.contains { $0.id == "play" } == opaque)
    var events: [SavedCommandNotification.Event] = []
    var posts = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      presentNotification: { _, event in events.append(event); return true },
      postKeyboardSequence: { sent, _, target in
        #expect(sent == sequence && target == app)
        posts += 1
        return true
      },
      openEditor: {}
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    if opaque { await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play") } }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play", origin: origin) }
    #expect(try await runner.run("play", origin: origin, matchedApplication: app) == .succeeded)
    #expect(posts == 1 && events == [.success("Playback")])
  }

  @Test func `standalone playback distinguishes exact press from inherited edges and requires review`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let once = #""allowRepeat":false,"#
    func chord(_ key: String) -> String { #"{"key":"\#(key)","modifiers":["r@"]}"# }
    let draft = try await imported([
      row("play", chord("g"), command: output, options: once),
      row("repeat", chord("h"), command: output),
      row(
        "unknown",
        chord("i"),
        command: output.replacingOccurrences(of: #""b""#, with: #""unresolved-key""#),
        options: once
      ),
      row("submit", chord("j"), command: output.replacingOccurrences(of: #""b""#, with: #""↩""#), options: once),
      row("bare", #"{"key":"k"}"#, command: output, options: once),
      row("incoming", chord("l"), command: output, options: once),
      row("path", chord("v") + "," + chord("l"), command: #"{"futureCommand":{}}"#),
      row("timed", chord("m"), command: output, options: once + #""holdDuration":0.1,"#),
      row("invalid", chord("o"), command: output, options: once + #""holdDuration":true,"#),
      row("enter", chord("p"), command: output.replacingOccurrences(of: #""b""#, with: #""⌅""#)),
      row("competing", chord("n"), command: output, options: once),
      row("blocked", chord("n"), command: #"{"futureCommand":{}}"#),
    ], bundle: bundle)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    #expect(pending.file?.requiresActivationReview == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["play", "repeat", "timed"])
    #expect(routes["repeat"]?.usesPlaybackEdges == true)
    #expect(routes["timed"]?.playbackHoldDuration == 0.1)
    #expect(routes["timed"]?.prefixHoldMilliseconds == nil)
    let route = try #require(routes["play"])
    #expect(route.isStandalonePlayback && route.dispatchesRepeat == nil)
    var changed = try #require(approved.file)
    changed.configurations[0].groups[0]
      .rule = .init(#"{"allowedBundleIdentifiers":["\#(bundle)","org.example.other"]}"#)
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"]?.allowedBundles.count == 2)
    changed = try #require(approved.file)
    changed.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(output.replacingOccurrences(
      of: "Playback",
      with: "Changed"
    ))
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    changed = try #require(approved.file)
    try changed.setCommandEnabled(
      false,
      commandID: "keys",
      at: .init(configurationID: "c", groupID: "g", workflowID: "play")
    )
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [Command.KeyboardSequence] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        deliveries.append(sequence)
        return true
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play", origin: origin) }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(
      "repeat",
      origin: origin,
      matchedApplication: app
    ) }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        do { _ = try await runner.run(id, origin: origin, matchedApplication: target) }
        catch { Issue.record(error) }
      }
    )
    let key = try #require(routes["timed"]?.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    let deadline = ContinuousClock.now + .seconds(2)
    while deliveries.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.type = .keyUp
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    _ = context.deliver(type: .keyUp, event: event)
    await Task.yield()
    #expect(deliveries.count == 1)
    #expect(deliveries.first?.layoutPlayback?.keys == [.init(label: "a", modifiers: [.rightShift]), .init(label: "b")])
  }

  @Test func `held standalone playback releases every saved arrow on reload and never queues a tap`() async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"↓"},{"key":"↓"}]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Page"}}}
    """#
    let draft = try await imported(
      [row("page", #"{"key":"j","modifiers":["^"]}"#, command: output)],
      bundle: app.bundleIdentifier
    )
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let key = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["page"]?.keys.first)
    var posted: [CGEvent] = []
    let (keyboard, context) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    func reload() {
      keyboard.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected queued tap") },
        runMatchedMenu: { _, _ in Issue.record("Unexpected queued tap") }
      )
    }
    reload()
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(context.deliver(type: .keyDown, event: event) == nil)
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown])
    reload()
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown, .keyUp, .keyUp])
    #expect(posted
      .allSatisfy {
        $0.getIntegerValueField(.keyboardEventKeycode) == kVK_DownArrow && $0.flags.contains(.maskNumericPad) })
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    _ = context.deliver(type: .keyDown, event: event)
    #expect(posted.count == 6)
  }

  @Test(arguments: [false, true], ["success", "stale", "unknown", "disabled", "mixed", "miss"])
  func `archived button predicates require separate window bound keyboard review`(
    suffix: Bool,
    scenario: String
  ) async throws {
    let app = try injectedKeyboardTarget()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let first = #"{"id":"a","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"One"}"#
    let second = #"{"id":"b","kind":"*","compare":{"equals":{}},"properties":["title"],"value":"Two"}"#
    let menu = #"""
    {"id":"m","kind":"menuButton","compare":{"hasSuffix":{}},"properties":["description"],"value":"Options"}
    """#
    let predicates = scenario == "mixed" ? first + "," + menu : suffix ? menu : first + "," + second
    let extra = scenario == "unknown" ? #""extra":1,"# : ""
    let command = #"""
    {"uiElementCommand":{\#(extra)"meta":{"id":"p","enabled":\#(scenario != "disabled"),"name":""},\#
    "predicates":[\#(predicates)]}}
    """#
    let draft = try await imported(
      [
        row("predicate", #"{"key":"k","modifiers":["@"]}"#, command: command)
          .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"concurrent""#)
      ],
      bundle: app.bundleIdentifier
    )
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    if ["unknown", "disabled", "mixed"].contains(scenario) {
      #expect(routes.isEmpty)
      return
    }
    let predicate = try #require(routes["predicate"]?.buttonPredicate)
    #expect(predicate == (suffix ? .menuDescriptionSuffix("Options") : .anyTitle(["One", "Two"])))
    #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["predicate"])
    if scenario == "stale" {
      file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = nil
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      return
    }
    var attempts = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      pressPredicate: { match, target, window in
        #expect(match == predicate && target == app && window == 42)
        attempts += 1
        return scenario != "miss"
      },
      openEditor: {}
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("predicate") }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run(
      "predicate",
      origin: origin,
      matchedApplication: app
    ) }
    if scenario == "miss" {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run(
        "predicate",
        origin: origin,
        matchedApplication: app,
        matchedWindowID: 42
      ) }
    } else {
      #expect(try await runner
        .run("predicate", origin: origin, matchedApplication: app, matchedWindowID: 42) == .succeeded)
    }
    #expect(attempts == 1)
  }

  @Test(arguments: [false, true], ["tap", "hold", "failure", "cancel", "incoming"])
  func `last application owns the terminal release only after a successful press`(
    double: Bool,
    scenario: String
  ) async throws {
    let app = try injectedKeyboardTarget()
    let key = #"{"key":"a","modifiers":["fn"]}"#
    let system = #"""
    {"systemCommand":{"kind":"activateLastApplication","meta":{"id":"effect","name":"Effect","enabled":true}}}
    """#
    var rows = [row(
      "last",
      double ? key + "," + key : key,
      command: system,
      options: double ? "" : #""allowRepeat":false,"#
    )]
    if scenario == "incoming" { rows.append(row("incoming", space + "," + key, command: #"{"futureCommand":{}}"#)) }
    if double { rows += [row("one", key + #",{"key":"b"}"#), row("two", key + #",{"key":"c"}"#)] }
    let draft = try await imported(rows, bundle: double ? app.bundleIdentifier : nil)
    var file = try #require(draft.document.file)
    if double {
      let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
      file.configurations[0].groups[0].workflows.removeLast(2)
      file.configurations[0].groups.append(.init(
        id: "global",
        name: "Global",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: globals
      ))
    } else { file.configurations[0].groups[0].rule = nil }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    if scenario == "incoming" {
      #expect(routes["last"] == nil)
      return
    }
    let route = try #require(routes["last"])
    #expect(route.peeksLastApplication && route.dispatchesRepeat == nil)
    let (input, sink) = try playbackKeyboard(app)
    defer { input.stop(); input.stopRemapping() }
    var calls: [String] = []
    try input.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in Issue.record("Ordinary peek release") },
      switchLastApp: { id, source, expected in
        #expect(id == "last")
        calls.append(expected == nil ? "press" : "return")
        return scenario == "failure" ? nil : .init(target: source, previous: source)
      },
      run: { _, _ in Issue.record("Manual fallback") }
    )
    func send(_ type: CGEventType, _ time: UInt64, repeated: Bool = false) throws {
      let event = try #require(CGEvent(
        keyboardEventSource: nil,
        virtualKey: route.keys[0].code,
        keyDown: type == .keyDown
      ))
      event.flags = .init(rawValue: route.keys[0].flags)
      event.timestamp = time * 1_000_000
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
      #expect(sink.deliver(type: type, event: event) == nil)
    }
    if double { try send(.keyDown, 1); try send(.keyUp, 5) }
    try send(.keyDown, 10)
    try send(.keyDown, 110, repeated: true)
    if scenario == "cancel" { input.cancelPeek() }
    try send(.keyUp, scenario == "tap" ? 510 : 511)
    let deadline = ContinuousClock.now + .seconds(1)
    let expected = scenario == "cancel" ? [] : scenario == "hold" ? ["press", "return"] : ["press"]
    while calls.count < expected.count, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == expected)
  }

  @Test(arguments: ["exact", "sibling", "incoming", "peek"])
  func `scoped system presses respect global Fn exclusions`(scenario: String) async throws {
    let action = scenario == "peek" ? "activateLastApplication" : "missionControl"
    let system = #"{"systemCommand":{"kind":"\#(action)","meta":{"id":"effect","name":"Effect","enabled":true}}}"#
    let first = space + #",{"key":"a"}"#
    var rows = [row("system", space, command: system)]
    if scenario == "sibling" { rows.append(row("other", first, command: #"{"futureCommand":{}}"#)) }
    if scenario == "incoming" { rows.append(row(
      "incoming",
      #"{"key":"t","modifiers":["fn"]},"# + space,
      command: #"{"futureCommand":{}}"#
    )) }
    rows += [row("one", first), row("two", space + #",{"key":"b"}"#)]
    let draft = try await imported(rows)
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let before = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(before["system"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    guard scenario == "exact" else {
      #expect(routes["system"] == nil)
      return
    }

    let route = try #require(routes["system"])
    #expect(route.overridesFunctionPrefix == true && route.dispatchesRepeat == nil && route.allowedBundles == [scope])
    #expect(routes.filter { $0.key != "system" } == before)
    #expect(before.count == 2 && before.values.allSatisfy { !$0.matchesScope(scope) })
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    let root = route.keys[0].signature
    #expect(session.keyDown(root, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(root, isRepeat: false, bundle: scope).match == .exact("system"))
    #expect(session.keyDown(root, isRepeat: true, bundle: scope).disposition == .suppress)
  }

  @Test(arguments: ["script", "menu", "exactHold"])
  func `standalone menu passes through a reserved continuation and its repeats`(scenario: String) async throws {
    let globalScript = scenario == "script"
    let app = try injectedKeyboardTarget()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Continue"},\#
    "tokens":[{"menuItem":{"name":"Debug"}},{"menuItem":{"name":"Continue"}}]}}
    """#
    let chord = #"{"key":"v","modifiers":["^"]}"#
    let sequence = #"{"key":"w","modifiers":["^"]},"# + chord
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    for timed in [true, false] {
      let other = globalScript ?
        #"""
        {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"fixture"}},"meta":{"id":"other",\#
        "name":"Script","enabled":true}}}
        """# :
        #"{"unknownCommand":{"meta":{"id":"other","enabled":true,"name":"Other"}}}"#
      let draft = try await imported(
        [
          row("menu", chord, command: menu, options: scenario == "exactHold" ? #""holdDuration":0.1,"# : ""),
          row(
            "sequence",
            sequence,
            command: other,
            options: timed ? #""holdDuration":0.05,"# : #""allowRepeat":false,"#
          )
        ],
        bundle: app.bundleIdentifier
      )
      var file = try #require(draft.document.file)
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      if globalScript {
        let reserved = file.configurations[0].groups[0].workflows.removeLast()
        file.configurations[0].groups.append(.init(
          id: "scripts",
          name: "Scripts",
          symbol: "",
          color: "",
          isEnabled: true,
          workflows: [reserved]
        ))
      }
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      file.requiresActivationReview = false
      let route = file.approvedImportedKeyboardRoutes(layout: layout)["menu"]
      if timed {
        #expect(route == nil)
        continue
      }
      let path = try #require(route?.guardedIncomingPaths?.first)
      if scenario == "exactHold" { #expect(route?.menuHoldDuration == 0.1 && route?.dispatchesRepeat == true) }
      let (keyboard, tap) = try playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var delivered: [String] = []
      try keyboard.replace(
        from: ConfigurationReader.parse(JSONEncoder().encode(file)),
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected dispatch") },
        runMatchedMenu: { id, _ in delivered.append(id) }
      )
      for (index, key) in (path + [path[1]]).enumerated() {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect((tap.deliver(type: .keyDown, event: event) == nil) == (index == 2))
        if index == 1 {
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
          #expect(tap.deliver(type: .keyDown, event: event) != nil)
        }
        event.type = .keyUp
        _ = tap.deliver(type: .keyUp, event: event)
      }
      let deadline = ContinuousClock.now + .seconds(1)
      while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(delivered == ["menu"])
    }
  }

  @Test func `playback guards one global incoming path across duplicate claims and modifier changes`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"},{"key":"b"}]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let chord = #"{"key":"j","modifiers":["@"]}"#
    let prefix = #"{"key":"m","modifiers":["fn"]},"#
    let draft = try await imported([
      row("play", chord, command: output, options: #""allowRepeat":false,"#),
      row("a", prefix + chord), row("b", prefix + chord),
      row("different", #"{"key":"k","modifiers":["fn"]},"# + chord),
    ], bundle: app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let paths = Array(file.configurations[0].groups[0].workflows.dropFirst())
    file.configurations[0].groups[0].workflows.removeLast(3)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: Array(paths.prefix(2))
    ))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["play"])
    #expect(route.guardedIncomingPaths?.map { $0.map(\.display) } == [["fn m", "@ j"]])
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runMatchedMenu: { id, _ in delivered.append(id) }
    )
    func press(_ key: ConfigurationFile.ImportedKeyboardRoute.Key) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let consumed = context.deliver(type: .keyDown, event: event) == nil
      event.type = .keyUp
      _ = context.deliver(type: .keyUp, event: event)
      return consumed
    }
    for key in try #require(route.guardedIncomingPaths?.first) {
      #expect(try !press(key))
    }
    #expect(try press(route.keys[0]))
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["play"])
    file.configurations[0].groups[1].workflows.append(paths[2])
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
  }

  @Test(arguments: [false, true], [2, 3])
  func `global Fn focus observes a plain incoming path and excludes scoped continuations`(
    timed: Bool,
    length: Int
  ) async throws {
    let app = try injectedKeyboardTarget()
    let key = #"{"key":"i","modifiers":["fn"]}"#
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowLowerLeftQuarter","meta":{"id":"step","enabled":true,\#
    "name":"Focus"}}}
    """#
    let blocked = #"{"futureCommand":{}}"#
    let draft = try await imported([
      row("focus", key, command: focus),
      row(
        "globalPath",
        space + (length == 3 ? #",{"key":"n","modifiers":["fn"]},"# : ",") + key,
        command: blocked,
        options: timed ? #""holdDuration":0.05,"# : ""
      ),
      row("localPath", #"{"key":"j","modifiers":["fn"]},"# + key, command: blocked),
    ])
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.prefix(2))
    file.configurations[0].groups[0].workflows.removeFirst(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    await file.migrateLegacyKeyboardTriggers()
    #expect(file.configurations[0].groups[1].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["focus"]
    if timed {
      #expect(route == nil)
      return
    }
    #expect(route?.excludedBundleIdentifiers == [scope])
    let path = try #require(route?.guardedIncomingPaths?.first)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in delivered.append(id) }
    )
    try #require(path.count == length)
    for (index, stroke) in (path + [path[length - 1]]).enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
      event.flags = .init(rawValue: stroke.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect((tap.deliver(type: .keyDown, event: event) == nil) == (index == length))
      event.type = .keyUp
      _ = tap.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["focus"])
  }

  @Test(arguments: ["review", "switcher", "duplicate", "timed", "return", "repeat", "incoming"])
  func `global Fn menu and key pairs reserve siblings without overriding scoped roots`(scenario: String) async throws {
    let root = #"{"key":"j","modifiers":["fn"]}"#
    let menuKey = #"{"key":"k","modifiers":["fn"]}"#
    let outputKey = #"{"key":"l","modifiers":["fn"]}"#
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"pick","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
    {"menuItem":{"name":"Show"}}]}}
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == "return" ? "↩" : "a")","modifiers":["@"]}]}}},"meta":{"id":"keys",\#
    "enabled":true,"name":"Playback"}}}
    """#
    let blocked = #"{"futureCommand":{}}"#
    let switcher = #"""
    {"builtInCommand":{"kind":{"windowSwitcher":{}},"meta":{"id":"pickWindow","enabled":true,"name":"Choose"}}}
    """#
    let draft = try await imported([
      row("menu", root + "," + menuKey, command: menu),
      row(
        "key",
        root + "," + outputKey,
        command: output,
        options: scenario == "repeat" ? "" : #""allowRepeat":false,"#
      ),
      row(
        "reserved",
        root + "," + (scenario == "duplicate" ? menuKey : root),
        command: scenario == "review" ? blocked : switcher,
        options: scenario == "timed" ? #""holdDuration":0.1,"# : #""allowRepeat":false,"#
      )
      .replacingOccurrences(of: #""id":"reserved""#, with: #""id":"reserved","execution":"serial""#),
      row("incoming", space + "," + root, command: blocked),
    ])
    var file = try #require(draft.document.file)
    let count = scenario == "incoming" ? 4 : 3
    let globals = Array(file.configurations[0].groups[0].workflows.prefix(count))
    file.configurations[0].groups[0].workflows.removeFirst(count)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    guard scenario == "review" || scenario == "switcher" else {
      #expect(routes["menu"] == nil && routes["key"] == nil && routes["reserved"] == nil)
      return
    }

    if scenario == "switcher" {
      let route = try #require(routes["reserved"])
      #expect(route.windowSwitcherDigest != nil && route.dispatchesRepeat == nil)
      #expect(rules.contains { $0.workflowID == "reserved" && $0.requiresOwnedPrefix && !$0.allowRepeat })
      var unowned = file
      unowned.configurations[0].groups[1].workflows[0].importedKeyboardRoute = nil
      #expect(unowned.approvedImportedKeyboardRoutes(layout: layout)["reserved"] == nil)
      var changed = file
      changed.configurations[0].groups[1].workflows[2]
        .trigger = .init(#"{"keyboardShortcuts":{"allowRepeat":true,"shortcuts":[\#(root),\#(root)]}}"#)
      #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["reserved"] == nil)
      changed = file
      changed.configurations[0].groups[1].workflows[2].commands[0].legacyPayload = .init(switcher.replacingOccurrences(
        of: "Choose",
        with: "Changed"
      ))
      #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["reserved"] == nil)
      let app = try injectedKeyboardTarget()
      var presentations = 0
      var current: (() -> Bool)?
      var secure = true
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        canPost: { true },
        secureInput: { secure },
        presentSwitcher: { source, check in
          #expect(source == app && check())
          presentations += 1
          current = check
          return nil
        },
        openEditor: {}
      )
      defer { runner.stop() }
      try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("reserved") }
      let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
      #expect(try await runner.run("reserved", origin: origin, matchedApplication: app) == .noOp)
      secure = false
      #expect(try await runner.run("reserved", origin: origin, matchedApplication: app) == .succeeded)
      try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(changed)))
      #expect(current?() == false)
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run("reserved", origin: origin, matchedApplication: app)
      }
      #expect(presentations == 1)
    }

    let pick = try #require(routes["menu"])
    let key = try #require(routes["key"])
    #expect(pick.dispatchesRepeat == true && key.dispatchesRepeat == nil && key.guardedSharedPlayback == true)
    let first = pick.keys[0].signature
    for terminal in [first, pick.keys[1].signature, key.keys[1].signature] {
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: scope) == .noMatch)
      #expect(session.receive(first, at: .milliseconds(1), frontmostBundleIdentifier: "other") == .partial)
      _ = session.release(keyCode: first.keyCode)
      let match = session.receive(terminal, at: .milliseconds(2), frontmostBundleIdentifier: "other")
      #expect(match ==
        (terminal == first ? (scenario == "switcher" ? .exact("reserved") : .unavailable) :
          .exact(terminal == pick.keys[1].signature ? "menu" : "key")))
    }
  }

  @Test(arguments: ["ö", "ä"])
  func `disabled menu preserves scoped playback only on a resolving layout`(label: String) async throws {
    let commands = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":false},"tokens":[{"menuItem":{"name":"View"}}]}},\#
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)",\#
    "modifiers":["r@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let chord = #"{"key":"8","modifiers":["~","@"]}"#
    let draft = try await imported([row("play", chord, command: commands)])
    var file = try #require(draft.document.file)
    let saved = file.configurations[0].groups[0].workflows[0]
    let swedish = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.Swedish").legacyShortcutLookup()
    let us = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    #expect(saved.importedKeyboardRoute == nil)
    #expect(file.legacyKeyboardRoutes(layout: us, requireMarker: false)["play"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: swedish)
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: swedish)["play"])
    #expect(route.usesPlaybackEdges && route.replacement == nil && route.allowedBundles == [scope])
    #expect(route.generatedKeyboardSequence?.layoutPlayback?.keys.first?.label == label)
    #expect(file.approvedImportedKeyboardRoutes(layout: us)["play"] == nil)
    let reviewed = file.configurations[0].groups[0].workflows[0]
    #expect(reviewed.commands.map { $0.legacyPayload?.source } == saved.commands.map { $0.legacyPayload?.source })
    #expect(reviewed.trigger?.source == saved.trigger?.source)
  }

  @Test(arguments: [false, true])
  func `playback with a disabled sibling requires an isolated modified chord`(scoped: Bool) async throws {
    let app = try injectedKeyboardTarget()
    let disabled = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":false},"tokens":[{"menuItem":{"name":"View"}}]}},
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let chord = #"{"key":"j","modifiers":["^"]}"#
    let draft = try await imported([
      row("play", chord, command: disabled + output),
      row(
        "submit",
        #"{"key":"k","modifiers":["^"]}"#,
        command: disabled + output.replacingOccurrences(of: #""a""#, with: #""↩""#)
      ),
      row("bare", #"{"key":"b"}"#, command: disabled + output),
      row("other", space + "," + chord),
    ], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    if !scoped { file.configurations[0].groups[0].rule = nil }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
    file.configurations[0].groups[0].workflows.removeLast()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["play"]?.usesPlaybackEdges == true && routes["play"]?.replacement == nil)
    #expect(routes["submit"] == nil && routes["bare"] == nil)
    var posted: [CGEvent] = []
    let (keyboard, tap) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") }
    )
    let key = try #require(routes["play"]?.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.type = .keyUp
    #expect(tap.deliver(type: .keyUp, event: event) == nil)
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyUp])
    #expect(posted.map { $0.getIntegerValueField(.keyboardEventAutorepeat) } == [0, 1, 0])
    #expect(posted
      .allSatisfy { $0.flags.contains(.maskCommand) && $0.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_A })
    try file.setCommandEnabled(
      true,
      commandID: "menu",
      at: .init(configurationID: "c", groupID: "g", workflowID: "play")
    )
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
  }

  @Test(arguments: [
    "fresh",
    "opaque",
    "repeat",
    "same",
    "missing",
    "duplicate",
    "enabled",
    "last",
    "serial",
    "unknown"
  ])
  func `reviewed mode switch uses session IDs and later untimed owners`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let branch = space + #",{"key":"p"},"#
    let action = #"""
    {"builtInCommand":{"kind":{"userMode":{"action":"toggle","mode":{"id":"a","name":"Old","isEnabled":true}}},\#
    "meta":{"id":"toggle","enabled":true,"notification":"\#(scenario == "unknown" ? "other" : "capsule")",\#
    "name":"First"}}}
    """#
    let disable = #"""
    {"builtInCommand":{"kind":{"userMode":{"action":"disable","mode":{"id":"\#(scenario == "same" ? "a" : "b")",\#
    "name":"Second","isEnabled":false}}},"meta":{"id":"off","enabled":true,"name":"Off"}}}
    """#
    let disabled = #"{"futureCommand":{"meta":{"id":"extra","name":"Other","enabled":\#(scenario == "enabled")}}}"#
    let change = row(
      "switch",
      branch + #"{"key":"s"}"#,
      command: [action, disable, disabled].joined(separator: ","),
      options: #""holdDuration":0.1,"allowRepeat":\#(scenario == "repeat"),"#
    )
    .replacingOccurrences(
      of: #""name":"Open""#,
      with: #""name":"Open","execution":"\#(scenario == "serial" ? "serial" : "concurrent")""#
    )
    let other = row("owner", branch + #"{"key":"g"}"#, options: #""allowRepeat":false,"#)
    let a = #"{"id":"a","name":"Renamed","isEnabled":true}"#
    let b = #"{"id":"b","name":"Second","isEnabled":true}"#
    let definitions = scenario == "missing" ? [a] : scenario == "duplicate" ? [a, b, b] : [a, b]
    let enable = #"""
    {"id":"enable","name":"Enable","commands":[{"builtInCommand":{"kind":{"userMode":{"action":"enable",\#
    "mode":\#(b)}},"meta":{"id":"on","name":"Enable","enabled":true}}}]}
    """#
    let rows = [row("root", space + #",{"key":"n"}"#)] + (scenario == "last" ? [other, change] : [change, other]) +
      [enable]
    let pair = """
    ,{"id":"conditional","name":"Conditional","userModes":[\(a)],"workflows":[
      {"id":"pair","name":"Keys","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\
    "shortcuts":[{"key":"7","modifiers":["fn"]}]}},
       "commands":[
         {"futureCommand":{"meta":{"id":"before","name":"Before","enabled":false}}},
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["$",\
    "^","~","@"]}]}}},"meta":{"id":"first","name":"First","enabled":true}}},
         {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["$",\
    "^","~","@"]}]}}},"meta":{"id":"second","name":"Second","enabled":true}}},
         {"futureCommand":{"meta":{"id":"after","name":"After","enabled":false}}}
       ]} ]}
    """
    let source = #"""
    [{"id":"c","name":"Config","userModes":[\#(definitions.joined(separator: ","))],"groups":[{"id":"g",\#
    "name":"Group","workflows":[\#(rows.joined(separator: ","))]}\#(scenario == "fresh" ? pair : "")]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    if scenario == "opaque" {
      let saved = file.configurations[0].groups[0].workflows[1].commands[0]
      file.configurations[0].groups[0].workflows[1].commands[0] = .init(
        id: saved.id,
        name: saved.name,
        isEnabled: true,
        kind: saved.kind,
        content: .unsupported,
        legacyPayload: saved.legacyPayload
      )
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if scenario == "fresh" { try file.importOriginalKeyboardTriggers(in: "conditional", layout: layout) }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    file = try #require(approved.file)
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["switch"]
    guard ["fresh", "opaque"].contains(scenario) else {
      #expect(route == nil)
      return
    }

    let keys = try #require(route?.keys)
    #expect(route?.modeSwitch?.toggleID == "a" && route?.modeSwitch?.disableID == "b")
    var events: [SavedCommandNotification.Event] = []
    var posted: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      presentNotification: { id, event in
        #expect(id == "toggle")
        events.append(event)
        return true
      }, postKeyboardSequence: { command, _, target in
        #expect(target == app)
        posted.append(command.meta.id)
        return true
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
    runner.loadConfiguration(approved)
    #expect(runner.legacyUserModes.enabledModes.isEmpty)
    if scenario == "opaque" {
      #expect(file.activationReview().keyboardOnlyWorkflows.contains { $0.id == "switch" })
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("switch") }
    }
    #expect(try await runner.run("enable") == .succeeded)
    #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "b")])
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    if scenario == "fresh" { #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .noOp) }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        do { _ = try await runner.run(id, origin: origin, matchedApplication: target) }
        catch { Issue.record(error) }
      }
    )
    for key in keys {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      for (type, repeating) in [(CGEventType.keyDown, 0), (.keyDown, 1), (.keyUp, 0)] {
        event.type = type
        event.setIntegerValueField(.keyboardEventAutorepeat, value: Int64(repeating))
        #expect(tap.deliver(type: type, event: event) == nil)
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while events.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(runner.legacyUserModes.enabledModes == [.init(configurationID: "c", modeID: "a")])
    #expect(events == [.success("First: ✅")])
    if scenario == "fresh" {
      #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .succeeded)
      #expect(posted == ["first", "second"])
    }
    #expect(try await runner.run("switch", origin: origin, matchedApplication: app) == .succeeded)
    #expect(runner.legacyUserModes.enabledModes.isEmpty)
    if scenario == "fresh" {
      #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .noOp)
      #expect(posted == ["first", "second"])
    }
    #expect(events == [.success("First: ✅"), .success("First: ⏸️")])
    file.configurations[0].groups[0].workflows[1].commands[0].legacyPayload = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["switch"] == nil)
  }

  @Test(arguments: [
    "success",
    "unowned",
    "repeat",
    "wrongProperty",
    "missing",
    "menuMiss",
    "focus",
    "secure",
    "changed"
  ])
  func `timed menu presses only a newly selected tab button`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"","enabled":true},"tokens":[{"menuItem":{"name":"View"}},\#
    {"menuItem":{"name":"Panels"}},{"menuItem":{"name":"Sample"}}]}}
    """#
    let button = #"""
    {"uiElementCommand":{"meta":{"id":"b","name":"","enabled":true},"predicates":[{"id":"p","kind":"*",\#
    "compare":{"equals":{}},"properties":["\#(scenario == "wrongProperty" ? "identifier" : "title")"],\#
    "value":"Filter"}]}}
    """#
    let delay = #""holdDuration":0.05,"#
    let tab = row(
      "tab",
      space + #",{"key":"e"}"#,
      command: menu + "," + button,
      options: delay + (scenario == "repeat" ? #""allowRepeat":true,"# : "")
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    let draft = try await imported([
      row("owner", space + #",{"key":"p","modifiers":["r$"]}"#, command: menu, options: delay), tab,
      row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#),
    ], bundle: app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if scenario == "unowned" { file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil }
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["tab"]
    if ["unowned", "repeat", "wrongProperty"].contains(scenario) {
      #expect(route == nil)
      return
    }
    #expect(route?.sheetHandoff?.tabTitle == "Sample" && route?.prefixHoldMilliseconds == 57 && route?
      .dispatchesRepeat == nil)
    var events: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { scenario == "focus" && events.last == "menu" ? nil : app },
      hasAccessibility: { true },
      captureTab: { target, window, title in
        #expect(target == app && window == 42 && title == "Sample")
        events.append("capture")
        if scenario == "missing" { return nil }
        return { value in events.append(value); return scenario != "changed" }
      },
      pressSheetButton: { _, _, _ in Issue.record("Sheet fallback"); return false },
      pickOriginalMenuBar: { _, _ in events.append("menu"); return scenario != "menuMiss" },
      secureInput: { scenario == "secure" && events.last == "menu" },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
    runner.loadConfiguration(document)
    if scenario == "success" {
      let (input, sink) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
      defer { input.stop(); input.stopRemapping() }
      input.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected fallback") },
        runMatchedMenu: { _, _ in Issue.record("Unexpected menu") },
        runWindow: { id, target, window in
          let result = try? await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
            matchedApplication: target,
            matchedWindowID: window
          )
          #expect(result == .succeeded)
        }
      )
      let keys = try #require(route?.keys)
      for (index, key) in keys.enumerated() {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(sink.deliver(type: .keyDown, event: event) == nil)
        if index == 0 { try await Task.sleep(for: .milliseconds(80)) }
      }
      let deadline = ContinuousClock.now + .seconds(1)
      while events.last != "Filter", ContinuousClock.now < deadline { await Task.yield() }
      #expect(events == ["capture", "menu", "Filter"])
      return
    }
    let result = try? await runner.run(
      "tab",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
      matchedWindowID: 42
    )
    #expect(result != .succeeded)
    #expect(events == (scenario == "missing" ? ["capture"] : scenario == "changed" ? ["capture", "menu", "Filter"] : [
      "capture",
      "menu"
    ]))
  }

  @Test(arguments: Array(0 ... 20))
  func `serial search tries every menu and requires verified selection before posting`(scenario: Int) async throws {
    let app = try injectedKeyboardTarget()
    let menus = (0 ..< 3).map { i in
      #"""
      {"menuBarCommand":{"meta":{"id":"m\#(i)","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Find"}},\#
      {"menuItem":{"name":"Path \#(i)"}}]}}
      """#
    }
    let key = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == 13 ? "↩" : "d")","modifiers":["$","@"]}]}}},"meta":{"id":"key",\#
    "name":"","enabled":true}}}
    """#
    let search = row(
      "search",
      space + #",{"key":"w"}"#,
      command: (menus + [key]).joined(separator: ","),
      options: #""holdDuration":0.05,"allowRepeat":\#(scenario == 12),"#
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    let draft = try await imported(
      [search, row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#)],
      bundle: app.bundleIdentifier
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if [12, 13].contains(scenario) {
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["search"])
    #expect(route.serialSelectionSearch == true && route.prefixHoldMilliseconds == 57 && route.dispatchesRepeat == nil)
    var calls: [String] = []
    var picked = false
    var access = true, posting = true
    let runner = ServiceRunner(
      frontmostApplication: { scenario == 11 && !calls.isEmpty ? nil : app },
      hasAccessibility: { access },
      canPost: { posting },
      pickOriginalMenuBar: { menu, _ in
        let index = calls.count
        calls.append(menu.meta.id)
        if scenario == 9, index == 1 { throw CancellationError() }
        let hit = scenario >= 8 || scenario & (1 << index) != 0
        picked = picked || hit
        return hit
      }, captureSelectionSearch: { _ in
        if scenario == 8 { return nil }
        if scenario == 17 { access = false }
        if scenario == 18 { posting = false }
        return { success in
          #expect(access && posting)
          if calls.count == 3 {
            if scenario == 19 { access = false }
            if scenario == 20 { posting = false }
          }
          #expect(success == picked)
          return !(scenario == 10 && calls.count == 3 || scenario == 14 && calls.count == 1)
        }
      }, secureInput: { scenario == 15 || scenario == 16 && calls.count == 3 },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        calls.append(sequence.meta.id)
        return true
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    do {
      _ = try await runner.run(
        "search",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    } catch { #expect(scenario >= 8, "\(error), calls: \(calls)") }
    let expected = [8: [], 9: ["m0", "m1"], 11: ["m0"], 14: ["m0"], 15: [], 17: [], 18: []][scenario] ?? [
      "m0",
      "m1",
      "m2"
    ]
    let trace = expected + ((1 ... 7).contains(scenario) ? ["key"] : [])
    #expect(calls == trace)
  }

  @Test(arguments: ["uniform", "mixed", "duplicate", "retained"])
  func `timed function menu changes modifiers only after the scoped family hold`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let delay = #""holdDuration":0.05,"#
    let shifted = #",{"key":"p","modifiers":["r$"]}"#
    let blocked = #"{"futureCommand":{}}"#
    let draft = try await imported([
      row("menu", space + shifted, command: menu, options: delay),
      row("reserved", space + (scenario == "duplicate" ? shifted : #",{"key":"w"}"#), command: blocked, options: delay),
      row("other", space + #",{"key":"e"}"#, command: blocked, options: delay),
      row(
        "modified",
        space + #",{"key":"/","modifiers":["fn"]},{"key":"w","modifiers":["fn"]}"#,
        command: blocked,
        options: delay
      ),
      row(
        "nested",
        space + #",{"key":"/"},{"key":"g"}"#,
        command: menu,
        options: scenario == "mixed" ? "" : delay +
          (scenario == "retained" ? #""keepLastPartialMatch":true,"# : #""allowRepeat":false,"#)
      ),
      row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#),
    ], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    guard scenario == "uniform" else {
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      return
    }

    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(approved.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["menu"])
    #expect(route.dispatchesRepeat == true && route.prefixHoldMilliseconds == 57 && route.claimsSharedPrefix == true)
    let scoped = rules
      .filter { $0.allowedBundleIdentifiers.contains(bundle) && $0.workflowID != "one" && $0.workflowID != "two" }
    #expect(scoped.count == 5)
    let nested = try #require(routes["nested"])
    #expect(nested.sharedMenuLeaf == true && nested.prefixHoldMilliseconds == 57 && nested.dispatchesRepeat == nil)
    let path = nested.keys.map(\.signature)
    let matcher = KeyboardTriggers.Matcher(rules: rules)
    var unowned = KeyboardTriggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
    #expect(unowned.receiveDecision(path[0], at: .zero, frontmostBundleIdentifier: bundle) { $0 == "nested" }
      .match == .noMatch)
    for interval in [1, 49, 57] {
      var session = KeyboardTriggers.SequenceSession(matcher: matcher, timeout: .seconds(1))
      #expect(session.receive(path[0], at: .zero, frontmostBundleIdentifier: bundle) == .partial)
      let middle = session.receiveDecision(path[1], at: .milliseconds(57), frontmostBundleIdentifier: bundle)
      #expect(middle.match == .partial && middle.replayTaps.isEmpty && session.heldPrefixSignature == path[0])
      #expect(session.releaseDecision(keyCode: path[1].keyCode, at: .milliseconds(58)).replayTaps.isEmpty)
      var cancelled = session
      _ = cancelled.release(keyCode: path[0].keyCode)
      #expect(cancelled.receive(path[2], at: .milliseconds(59), frontmostBundleIdentifier: bundle) == .noMatch)
      let leaf = session.receiveDecision(path[2], at: .milliseconds(57 + interval), frontmostBundleIdentifier: bundle)
      #expect(leaf.match == .exact("nested") && leaf.replayTaps.isEmpty)
    }
    for rule in scoped where rule.workflowID != "menu" && rule.workflowID != "nested" {
      #expect(!rule.isAvailable)
      var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
      #expect(session.receive(rule.signature, at: .zero, frontmostBundleIdentifier: bundle) == .partial)
      for (index, key) in rule.continuation.enumerated() {
        let match = session.receive(key, at: .milliseconds(57 * (index + 1)), frontmostBundleIdentifier: bundle)
        #expect(match == (index + 1 == rule.continuation.count ? .unavailable : .partial))
      }
    }
    var tap: MachPortSystem.EventTap.Context?
    var picks: [String] = []
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
        )
      },
      frontmost: { app },
      canPost: { true },
      hasAccess: { true },
      secureInput: { false },
      postReplay: { _, _ in Issue.record("Unexpected tap replay") }
    )
    try keyboard.startRemapping(remap: { event in
      if event.keyCode == kVK_Space { event.event.flags.insert(.maskSecondaryFn) }
      return true
    }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        picks.append(id)
      }
    )
    let context = try #require(tap)
    func send(_ key: UInt16, _ type: CGEventType, repeatDown: Bool = false, flags: CGEventFlags? = nil) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown))
      event.type = type
      event.flags = flags ?? (key == kVK_Space ? .maskNonCoalesced : .init(rawValue: route.keys[1].flags))
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatDown ? 1 : 0)
      let result = context.deliver(type: type, event: event)
      if type != .flagsChanged { #expect(result == nil) }
    }
    try send(route.keys[0].code, .keyDown)
    try await Task.sleep(for: .milliseconds(80))
    try send(UInt16(kVK_RightShift), .flagsChanged)
    for index in 0 ... 1 {
      try send(route.keys[1].code, .keyDown, repeatDown: index == 1)
      let deadline = ContinuousClock.now + .seconds(1)
      while picks.count <= index, ContinuousClock.now < deadline { await Task.yield() }
    }
    try send(route.keys[1].code, .keyDown, repeatDown: true, flags: [.maskShift, .maskNonCoalesced])
    await Task.yield()
    try send(route.keys[1].code, .keyUp)
    try send(route.keys[0].code, .keyUp)
    #expect(picks == ["menu", "menu"])
    try send(path[0].keyCode, .keyDown)
    try await Task.sleep(for: .milliseconds(80))
    for key in path.dropFirst() {
      try send(key.keyCode, .keyDown, flags: .init(rawValue: key.flags))
      if key == path.last { try send(key.keyCode, .keyDown, repeatDown: true, flags: .init(rawValue: key.flags)) }
      try send(key.keyCode, .keyUp, flags: .init(rawValue: key.flags))
    }
    try send(path[0].keyCode, .keyUp)
    let deadline = ContinuousClock.now + .seconds(1)
    while picks.count < 3, ContinuousClock.now < deadline { await Task.yield() }
    #expect(picks == ["menu", "menu", "nested"])
  }

  @Test func `shared timed app cycle replays early remapped taps and dispatches only after the hold`() async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let focus = #"""
    {"windowFocusCommand":{"kind":"moveFocusToNextWindowFront","meta":{"id":"step","name":"Cycle","enabled":true}}}
    """#
    let cycle = row(
      "cycle",
      space + #",{"key":"x","modifiers":["fn"]}"#,
      command: focus,
      options: #""allowRepeat":false,"holdDuration":0.1,"#
    )
    let draft = try await imported(
      [cycle, row("one", space + #",{"key":"g"}"#), row("two", space + #",{"key":"k"}"#)],
      bundle: bundle
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let updated = try await ConfigurationWriter.prepareEdit(in: draft.document) { file in
      let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
      file.configurations[0].groups[0].workflows.removeLast(2)
      file.configurations[0].groups.append(.init(
        id: "global",
        name: "Global",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: globals
      ))
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: updated.document).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["cycle"])
    #expect(route.prefixHoldMilliseconds == 114 && route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
    var tap: MachPortSystem.EventTap.Context?
    var replay: [UInt16] = []
    var delivered: [String] = []
    var focused = true
    let keyboard = KeyboardActivation(
      makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
        )
      },
      frontmost: { focused ? app : nil },
      canPost: { true },
      hasAccess: { true },
      secureInput: { false },
      postReplay: { event, pid in
        #expect(pid == app.processIdentifier && event.flags.contains(.maskSecondaryFn))
        #expect(event.type == (replay.count.isMultiple(of: 2) ? .keyDown : .keyUp))
        replay.append(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
      }
    )
    try keyboard.startRemapping(
      remap: { event in event.event.flags.insert(.maskSecondaryFn); return true },
      onDisruption: { _ in }
    )
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured target") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        delivered.append(id)
      }
    )
    let context = try #require(tap)
    func send(_ code: UInt16, _ type: CGEventType) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
      event.flags = .maskNonCoalesced
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      #expect(context.deliver(type: type, event: event) == nil)
    }
    let root = route.keys[0].code, leaf = route.keys[1].code
    try send(root, .keyDown)
    try send(root, .keyUp)
    #expect(replay == [root, root])
    try send(root, .keyDown)
    focused = false
    try send(root, .keyUp)
    focused = true
    try send(root, .keyDown)
    let modifier = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: true))
    modifier.type = .flagsChanged
    modifier.flags = [.maskShift, .maskNonCoalesced]
    modifier.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    _ = context.deliver(type: .flagsChanged, event: modifier)
    try send(root, .keyUp)
    #expect(replay == [root, root])
    try send(root, .keyDown)
    try send(leaf, .keyDown)
    try send(root, .keyUp)
    try send(leaf, .keyUp)
    #expect(replay == [root, root, root, root, leaf, leaf] && delivered.isEmpty)
    try send(root, .keyDown)
    try await Task.sleep(for: .milliseconds(130))
    try send(leaf, .keyDown)
    try send(leaf, .keyUp)
    try send(root, .keyUp)
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["cycle"] && replay.count == 6)
  }

  @Test(arguments: ["plainLast", "timedLast", "leader", "submit", "duplicate"])
  func `a timed function tap follows the saved scoped partial owner`(scenario: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = #"{"openCommand":{"path":"\#(directory.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let label = scenario == "submit" ? "↩" : "a"
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)",\#
    "modifiers":["@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Tap"}}}
    """#
    let tap = row(
      "tap",
      space + #",{"key":"d"}"#,
      command: output,
      options: #""allowRepeat":false,"holdDuration":0.1,"#
    )
    let sibling = row(
      "blocked",
      space + (scenario == "duplicate" ? #",{"key":"d"}"# : #",{"key":"r"}"#),
      command: #"{"futureCommand":{}}"#,
      options: scenario == "leader" ? #""leaderKey":true,"# : ""
    )
    let draft = try await imported((scenario == "timedLast" ? [sibling, tap] : [tap, sibling]) + [
      row(
        "held",
        #"{"key":"/"},{"key":"t"}"#,
        command: output,
        options: #""allowRepeat":false,"holdDuration":0.1,"keepLastPartialMatch":true,"#
      ),
      row("one", space + #",{"key":"f"},{"key":"a"}"#, command: folder),
      row("two", space + #",{"key":"/"},{"key":"b"}"#, command: #"{"futureCommand":{}}"#),
    ])
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    guard scenario == "plainLast" else {
      #expect(routes["tap"] == nil)
      return
    }

    let route = try #require(routes["tap"])
    let passive = try #require(routes["held"])
    #expect(passive.guardedPrecedingKeys == [route.keys[0]])
    #expect(route.guardedSharedPlayback == true && route.playbackHoldDuration == 0.1 && route
      .prefixHoldMilliseconds == nil)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    let root = route.keys[0].signature
    #expect(session.receive(root, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    #expect(session
      .receive(route.keys[1].signature, at: .milliseconds(1), frontmostBundleIdentifier: scope) == .exact("tap"))
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation.first)
    #expect(session.receive(root, at: .milliseconds(2), frontmostBundleIdentifier: scope) == .partial)
    #expect(session.receive(blocked, at: .milliseconds(3), frontmostBundleIdentifier: scope) == .unavailable)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["tap"] == nil)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["held"] == passive)
  }

  @Test(arguments: [
    "next --wrap",
    "previous --wrap",
    "back",
    "back --wrap",
    "next --wrap; true",
    "previous --wrap --extra",
    "incoming",
    "repeat",
    "desktop 3",
    "desktop 0",
    "desktop 03",
    "window.move.to-desktop 5",
    "window.move.to-desktop -1",
    "window.move.to-desktop 2 --extra",
    "workspace"
  ])
  func `reviewed Space bridges dispatch native navigation only for exact owners`(_ scenario: String) async throws {
    let move = scenario.hasPrefix("window.") || scenario == "workspace"
    let key = move ? #"{"key":"5","modifiers":["@","fn"]}"# : #"{"key":"j","modifiers":["fn"]}"#
    let suffix = ["incoming", "repeat"].contains(scenario) ? "back" : scenario
    let invocation = scenario == "workspace" ? "window.move.to-desktop 5" : (move ? suffix : "space." + suffix)
    let source = #"""
    #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run \#(invocation)
    """#
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"bridge",\#
    "name":"Space","enabled":true}}}
    """#
    let bridge = row("navigate", key, command: command, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#)
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    var rows = [row("older", key), bridge]
    if scenario == "incoming" { rows.append(row("incoming", space + "," + key)) }
    if scenario == "workspace" {
      let workspace = #"""
      {"bundledCommand":{"kind":{"workspace":{"command":{"id":"workspace","applications":[],\#
      "appToggleModifiers":["@"],"hideOtherApps":false}}},"meta":{"id":"ws","name":"Workspace","enabled":false}}}
      """#
      rows.append(row("toggle", #"{"key":"5","modifiers":["fn"]}"#, command: open + "," + workspace))
    }
    let draft = try await imported(rows)
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "navigate")
    await file.migrateLegacyKeyboardTriggers()
    #expect(try file.workflow(at: address).importedKeyboardRoute == nil)
    guard ["next --wrap", "previous --wrap", "back", "desktop 3", "window.move.to-desktop 5"].contains(scenario) else {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
        try file.importOriginalKeyboardTrigger(
          at: address,
          layout: layout
        ) }
      return
    }

    try file.importOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id).contains("navigate"))
    #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id).contains("navigate"))
    let reviewed = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
    let app = try injectedKeyboardTarget()
    var effects = [String]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .space(.adjacent(.next, wrap: true)): effects.append("next --wrap")
        case .space(.adjacent(.previous, wrap: true)): effects.append("previous --wrap")
        case .space(.back): effects.append("back")
        case .space(.desktop(3)): effects.append("desktop 3")
        case .moveWindowToDesktop(5): effects.append("window.move.to-desktop 5")
        default: Issue.record("Unexpected effect")
        }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(reviewed.document)
    _ = try await runner.run(
      "navigate",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(effects == [scenario])
    file = try #require(reviewed.document.file)
    var preferred = file
    preferred.configurations[0].preferredImportedKeyboardGroupIDs = ["g"]
    #expect(preferred.approvedImportedKeyboardRoutes(layout: layout)["navigate"] == nil)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    try keyboard.replace(
      from: reviewed.document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected fallback") },
      runMatchedMenu: { id, _ in delivered.append(id) }
    )
    let stroke = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["navigate"]?.keys.first)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
    event.flags = .init(rawValue: stroke.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    event.type = .keyUp
    _ = tap.deliver(type: .keyUp, event: event)
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(delivered == ["navigate"])
    let replacement = bridge.replacingOccurrences(
      of: invocation,
      with: suffix == "back" ? "space.next --wrap" : "space.back"
    )
    let changed = try await imported([replacement])
    var stale = file
    stale.configurations[0].groups[0].workflows[1].commands = try #require(changed.document.file).workflow(at: address)
      .commands
    #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["navigate"] == nil)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["navigate"] == nil)
  }

  @Test(arguments: [
    "left",
    "right",
    "up",
    "down",
    "next-in-app",
    "previous-in-app",
    "next-in-space",
    "previous-in-space",
    "cycle-stack",
    "previous-in-stack",
    "left; true",
    "left --detach",
    "unknown"
  ])
  func `reviewed focus bridge runs only its native command and never authorizes shell`(_ suffix: String) async throws {
    let key = #"{"key":"h","modifiers":["fn"]}"#
    let source = #"""
    #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run window.focus.\#(suffix)
    """#
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"bridge",\#
    "name":"Focus","enabled":true}}}
    """#
    let bridge = row("focus", key, command: command, options: #""allowRepeat":false,"#)
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"serial""#)
    let draft = try await imported([row("older", key), row("incoming", space + "," + key), bridge])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "focus")
    let archive = try file.workflow(at: address).commands[0].legacyPayload?.source
    let expected: [String: Command.WindowFocus.Kind] = [
      "left": .moveFocusToNextWindowOnLeft, "right": .moveFocusToNextWindowOnRight,
      "up": .moveFocusToNextWindowUpwards, "down": .moveFocusToNextWindowDownwards,
      "next-in-app": .moveFocusToNextWindowFront, "previous-in-app": .moveFocusToPreviousWindowFront,
      "next-in-space": .moveFocusToNextWindowGlobal, "previous-in-space": .moveFocusToPreviousWindowGlobal,
      "cycle-stack": .moveFocusToNextWindowInStack, "previous-in-stack": .moveFocusToPreviousWindowInStack,
    ]
    guard let kind = expected[suffix] else {
      #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
        try file.importOriginalKeyboardTrigger(
          at: address,
          layout: layout
        ) }
      return
    }

    try file.importOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let review = file.activationReview()
    #expect(review.keyboardOnlyWorkflows.map(\.id).contains("focus"))
    #expect(review.workflowsRequiringInlineShellApproval.map(\.id).contains("focus"))
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["focus"])
    #expect(route.windowFocusKind == kind && route.focusBridge?.incoming.count == 1)
    #expect(try file.workflow(at: address).commands[0].legacyPayload?.source == archive)
    let app = try injectedKeyboardTarget()
    var effects = [Command.WindowFocus.Kind]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case let .focus(kind) = action { effects.append(kind) } else { Issue.record("Unexpected action") }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(file.encoded()))
    _ = try await runner.run(
      "focus",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(effects == [kind])
    if suffix == "left" {
      let (keyboard, tap) = try playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var delivered: [String] = []
      try keyboard.replace(
        from: ConfigurationReader.parse(file.encoded()),
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected fallback") },
        runMatchedMenu: { id, _ in delivered.append(id) }
      )
      let prefix = try #require(route.focusBridge?.incoming.first?.prefix)
      for (index, stroke) in [prefix, route.keys[0], route.keys[0]].enumerated() {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
        event.flags = .init(rawValue: stroke.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect((tap.deliver(type: .keyDown, event: event) == nil) == (index == 2))
        event.type = .keyUp
        _ = tap.deliver(type: .keyUp, event: event)
      }
      let deadline = ContinuousClock.now + .seconds(1)
      while delivered.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(delivered == ["focus"])
    }
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["focus"] == nil)
  }

  @Test(arguments: ["exact", "suffix", "path", "repeat", "timed", "conflict", "concurrent", "sibling"])
  func `archived dismissal bridge only dispatches native dismissal as a reviewed leaf`(
    _ scenario: String
  ) async throws {
    let keys = space + #",{"key":"n","modifiers":["fn"]},{"key":"d","modifiers":["fn"]}"#
    let source = #"""
    #!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run \#
    system.notifications.dismiss
    """#
    let script = scenario == "path" ? source
      .replacingOccurrences(of: "/Applications", with: "/Other") : source + (scenario == "suffix" ? "; true" : "")
    let command = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"\#(script)"}},"meta":{"id":"bridge",\#
    "name":"Dismiss","enabled":true}}}
    """#
    let options = scenario == "repeat"
      ? ""
      : scenario == "timed" ? #""allowRepeat":false,"holdDuration":0.1,"# : #""allowRepeat":false,"#
    let execution = scenario == "concurrent" ? "concurrent" : "serial"
    let bridge = row("dismiss", keys, command: command + (scenario == "sibling" ? "," + open : ""), options: options)
      .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
    let folder = #"{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    var rows = [row("owner", space + #",{"key":"f"},{"key":"a"}"#, command: folder), bridge]
    if scenario == "conflict" { rows.append(row("later", keys, command: #"{"futureCommand":{}}"#)) }
    let draft = try await imported(rows)
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let archive = file.configurations[0].groups[0].workflows[1].commands.first?.legacyPayload
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["dismiss"] == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let review = file.activationReview()
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    guard scenario == "exact" else {
      #expect(routes["dismiss"] == nil)
      return
    }

    let route = try #require(routes["dismiss"])
    #expect(route.dismissalBridgeDigest != nil && route.sharedDismissal?.id == "bridge")
    #expect(review.keyboardOnlyWorkflows.map(\.id).contains("dismiss"))
    #expect(review.workflowsRequiringInlineShellApproval.map(\.id).contains("dismiss"))
    #expect(archive != nil && file.configurations[0].groups[0].workflows[1].commands.first?.legacyPayload?
      .source == archive?.source)
    var active = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    for key in route.keys.dropLast() {
      #expect(active.receive(key.signature, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    }
    #expect(active.receive(route.keys[2].signature, at: .zero, frontmostBundleIdentifier: scope) == .exact("dismiss"))
    let app = try injectedKeyboardTarget()
    var effects = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case .notification(.dismissNotification) = action { effects += 1 } else { Issue.record("Unexpected action") }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    _ = try await runner.run(
      "dismiss",
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(effects == 1)
    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    rules.removeAll()
    _ = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(session.receive(route.keys[0].signature, at: .zero, frontmostBundleIdentifier: scope) == .noMatch)
  }

  private func globalFunctionLeaves(directory: URL) async throws -> ConfigurationFile {
    let folder = #"{"openCommand":{"path":"\#(directory.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let branch = space + #",{"key":"n","modifiers":["fn"]},"#
    let plain = space + #",{"key":"p"},"#
    let bulk = #"{"systemCommand":{"kind":"fillAllOpenWindows","meta":{"id":"fill","name":"Fill","enabled":true}}}"#
    let tidy = #"""
    {"bundledCommand":{"kind":{"tidy":{"command":{"id":"plan","rules":[{"bundleIdentifier":"org.example.One",\#
    "tiling":"left"},{"bundleIdentifier":"org.example.One","tiling":"right"}]}}},"meta":{"id":"tidy","enabled":true,\#
    "name":"Tidy"}}}
    """#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["fn"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let options = #""allowRepeat":false,"#
    let draft = try await imported([
      row("folder", space + #",{"key":"f"},{"key":"a"}"#, command: folder),
      row("leaf", branch + #"{"key":"n","modifiers":["fn"]}"#, command: output, options: options),
      row("dismiss", branch + #"{"key":"d","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#, options: options),
      row("open", branch + #"{"key":"↩","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#, options: options),
      row("details", branch + #"{"key":"p","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#, options: options),
      row(
        "repeat",
        #"{"key":".","modifiers":["fn"]}"#,
        command: #"""
        {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat",\#
        "enabled":true}}}
        """#,
        options: options
      ),
      row(
        "submit",
        branch + #"{"key":"s","modifiers":["fn"]}"#,
        command: output.replacingOccurrences(of: #""a""#, with: #""↩""#),
        options: options
      ),
      row("fill", plain + #"{"key":"f"}"#, command: bulk, options: options),
      row(
        "minimize",
        plain + #"{"key":"m"}"#,
        command: bulk.replacingOccurrences(of: "fill", with: "minimize"),
        options: options
      ),
      row("repeatBulk", plain + #"{"key":"b"}"#, command: bulk),
      row("tidy", plain + #"{"key":"z"}"#, command: tidy, options: options).replacingOccurrences(
        of: #""name":"Open""#,
        with: #""name":"Open","execution":"serial""#
      ),
      row("repeatTidy", plain + #"{"key":"t"}"#, command: tidy).replacingOccurrences(
        of: #""name":"Open""#,
        with: #""name":"Open","execution":"serial""#
      ),
      row("concurrentTidy", plain + #"{"key":"c"}"#, command: tidy, options: options),
      row("earlier", plain + #"{"key":"d"},{"key":"d"}"#, command: output, options: options),
      row(
        "edges",
        plain + #"{"key":"d"},{"key":"d"}"#,
        command: #"""
        {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.Other",\#
        "bundleName":"Other","displayName":"Other","path":"/Applications/Other.app"},"meta":{"id":"disabled",\#
        "name":"Other","enabled":false}}},
        """# +
          output
      ),
      row("plainSubmit", plain + #"{"key":"s"}"#, command: output.replacingOccurrences(of: #""a""#, with: #""↩""#)),
    ])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    let owner = file.configurations[0].groups[0].workflows.removeFirst()
    file.configurations[0].groups.append(.init(
      id: "owner",
      name: "Owner",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [owner]
    ))
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["g"]
    file.configurations[0].groups[0].workflows[1].commands = [.init(
      id: "dismiss",
      name: "Dismiss",
      isEnabled: true,
      kind: "systemCommand",
      content: .dismissNotification(.init(id: "dismiss", name: "Dismiss"))
    )]
    file.configurations[0].groups[0].workflows[2].commands = [.init(
      id: "open",
      name: "Open",
      isEnabled: true,
      kind: "systemCommand",
      content: .openNotification(.init(id: "open", name: "Open"))
    )]
    file.configurations[0].groups[0].workflows[3].commands = [.init(
      id: "details",
      name: "Details",
      isEnabled: true,
      kind: "systemCommand",
      content: .openNotificationDetails(.init(id: "details", name: "Details"))
    )]
    file.configurations[0].groups[0].workflows[4].importedKeyboardRoute = nil
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    for owned in [false, true] {
      if owned { try file.importOriginalKeyboardTriggers(in: "owner", layout: layout) }
      file.requiresActivationReview = false
      var rules: [KeyboardTriggers.Rule] = []
      let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
      #expect(routes["submit"] == nil)
      #expect(routes["plainSubmit"] == nil && routes["repeatBulk"] == nil)
      #expect(routes["earlier"] == nil)
      #expect(routes["edges"]?.usesPlaybackEdges == true)
      #expect(routes["fill"]?.systemAction == "fillAllOpenWindows")
      #expect(routes["tidy"]?.reviewedTidy?.rules.map(\.tiling) == [.left, .right])
      #expect(routes["repeatTidy"] == nil && routes["concurrentTidy"] == nil)
      #expect(routes["dismiss"]?.sharedDismissal?.id == "dismiss")
      #expect(routes["leaf"]?.guardedSharedPlayback == true)
      #expect(routes["open"]?.sharedOpenNotification?.id == "open")
      #expect(routes["open"]?.keys.last?.code == 36)
      #expect(routes["details"]?.sharedOpenNotificationDetails?.id == "details")
      for id in ["leaf", "dismiss", "open", "details", "edges", "fill", "tidy"] {
        let keys = try #require(routes[id]?.keys)
        var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
        let first = session.receive(keys[0].signature, at: .zero, frontmostBundleIdentifier: scope)
        #expect(first == (owned ? .partial : .noMatch))
        if owned {
          for key in keys.dropFirst().dropLast() {
            #expect(session.receive(key.signature, at: .zero, frontmostBundleIdentifier: scope) == .partial)
          }
          #expect(session
            .receive(keys[keys.count - 1].signature, at: .zero, frontmostBundleIdentifier: scope) == .exact(id))
        }
      }
    }
    return file
  }

  @Test(arguments: ["menu", "window", "play", "repeat"])
  func `busy shortcuts consume other mapped presses without capturing unrelated input`(first: String) async throws {
    let app = RepeatTestApplication()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Choose"}}]}}
    """#
    let button = #"""
    {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},\#
    "properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}
    """#
    let play = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a",\#
    "modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let once = #""allowRepeat":false,"#
    let draft = try await imported([
      row("menu", #"{"key":"g","modifiers":["r@"]}"#, command: menu, options: once),
      row("window", #"{"key":"i","modifiers":["r@"]}"#, command: button),
      row("play", #"{"key":"j","modifiers":["r@"]}"#, command: play, options: once),
      row("pass", #"{"key":"⎋"}"#, command: menu, options: once + #""passthrough":true,"#),
    ], bundle: app.bundleIdentifier)
    var file = try #require(draft.document.file)
    let global = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let repeatRow = try #require(global.configurations[0].groups[0].workflows.first { $0.id == "repeat" })
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [repeatRow]
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == ["menu", "window", "play", "repeat", "pass"])
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in 42 })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls: [String] = []
    keyboard.replace(
      from: try ConfigurationReader.parse(file.encoded()),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) },
      runMatchedMenu: { id, _ in calls.append(id) },
      runWindow: { id, _, _ in calls.append(id) }
    )
    func press(_ id: String, plain: Bool = false, initial: Bool = false) throws {
      let key = try #require(routes[id]?.keys.first)
      let shouldPass = plain || id == "pass"
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = plain ? .maskNonCoalesced : .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let forwarded = tap.deliver(type: event.type, event: event) != nil
        if down || !initial { try #require(forwarded == shouldPass, "\(first) → \(id), down: \(down)") }
      }
    }
    try press(first, initial: true)
    for _ in 0 ..< 16 {
      for id in ["menu", "window", "play", "repeat", "pass"] where id != first { try press(id) }
      try press("menu", plain: true)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == [first])
  }

  @Test func `repeat rejects a reused PID between the keypress and dispatch`() async throws {
    let file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let key = try #require(file.approvedImportedKeyboardRoutes(layout: .current())["repeat"]?.keys.first)
    var app = RepeatTestApplication()
    var tap: MachPortSystem.EventTap.Context?
    var checks = 0
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { checks += 1; return true }, secureInput: { false })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    var calls = [String]()
    keyboard.replace(
      from: try ConfigurationReader.parse(file.encoded()),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) }
    )
    let sink = try #require(tap)
    for swap in [true, false] {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let result = sink.deliver(type: event.type, event: event)
        if down { #expect(result == nil) }
      }
      if swap { app = RepeatTestApplication() }
      let before = checks
      let deadline = ContinuousClock.now + .seconds(1)
      while checks == before, ContinuousClock.now < deadline { await Task.yield() }
      try #require(checks > before)
      #expect(calls == (swap ? [] : ["repeat"]))
    }
  }

  #if DEBUG
  @Test(arguments: [false, true])
  func `queued repeat cannot cross a keyboard interruption`(duringLookup: Bool) async throws {
    var file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    if duringLookup {
      let resize = #"""
      {"windowManagementCommand":{"animationDuration":0,"kind":{"increaseSize":{"by":20,"direction":"leading",\#
      "padding":4,"constrainedToScreen":true}},"meta":{"id":"grow","enabled":true,"name":"Grow"}}}
      """#
      let draft = try await imported(
        [row("resize", #"{"key":"g","modifiers":["@"]}"#, command: resize, options: #""allowRepeat":false,"#)],
        bundle: "com.example.Source",
        groupID: "resizeGroup"
      )
      let group = try #require(draft.document.file?.configurations[0].groups.first)
      file.configurations[0].groups.append(group)
      try file.importOriginalKeyboardTriggers(in: "resizeGroup", layout: .current())
      file.requiresActivationReview = false
    }
    try await checkInterruptedRepeat(file, target: duringLookup ? "resize" : "fill", repeatID: "repeat")
  }

  func checkInterruptedRepeat(_ file: ConfigurationFile, target: String, repeatID: String) async throws {
    let bytes = try file.encoded()
    let document = try ConfigurationReader.parse(bytes)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let key = try #require(routes[repeatID]?.keys.first)
    let route = try #require(routes[target])
    let duringLookup = route.reviewedResize != nil
    let app = RepeatTestApplication(), notifications = NotificationCenter()
    if let bundle = route.allowedBundles.first { app.bundle = bundle }
    var secure = false, access = true, active = true
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disruption,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { access }, hasAccess: { access }, secureInput: { secure })
    keyboard.makeBindingTap = { configuration in
      { signature, handler, disruption in
        .init(
          configuration: configuration,
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disruption,
          operations: .init(start: { _, _, context in context }, stop: { _, _, _ in })
        )
      }
    }
    let host = ModifierRemapRuntime.Host(
      hasAccess: { access },
      secureInput: { secure },
      sessionActive: { active },
      keyHeld: { _ in false },
      notifications: notifications
    )
    let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
    var effects = 0, calls = 0, completed = 0, lookups = 0
    var suspendLookup = false
    var release: CheckedContinuation<Void, Never>?
    defer { release?.resume() }
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { access },
      canPost: { access },
      focusedButtonWindow: { owner in
        lookups += 1
        if suspendLookup { await withCheckedContinuation { release = $0 } }
        return .init(id: 43, pid: owner.processIdentifier, launchDate: owner.launchDate)
      },
      secureInput: { secure }, recordAction: { action in
        switch action {
        case .originalSystem(.fillAllOpenWindows): #expect(!duringLookup)
        case let .management(kind): #expect(kind == route.reviewedResize?.kind)
        default: Issue.record("Unexpected effect"); return
        }
        effects += 1
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    runner.loadConfiguration(document)
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    var rule = ModifierRemapping.Document.WorkflowHold()
    rule.isEnabled = true
    try JSONEncoder().encode(ModifierRemapping.Document(workflowHold: rule)).write(to: url)
    defer { keyboard.stop(); runtime.stop(); runner.stop(); try? FileManager.default.removeItem(at: url) }
    func bind() {
      keyboard.replace(
        from: document,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, pid in
          calls += 1
          #expect(id == repeatID)
          let interrupted = suspendLookup
          do {
            let result = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
            #expect(result == (interrupted ? .noOp : .succeeded))
          } catch ServiceIPC.Failure.accessibilityRequired {
            #expect(interrupted && !access)
          } catch { Issue.record(error) }
          completed += 1
        }
      )
    }
    func waitFor(_ ready: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      try #require(ready())
    }
    func press(_ sink: MachPortSystem.EventTap.Context) throws {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let forwarded = sink.deliver(type: event.type, event: event)
        if down { try #require(forwarded == nil) }
      }
    }
    runtime.restoreKeyboardBindings = bind
    runtime.enable(from: url)
    try await waitFor { runtime.isWorkflowHoldActive }
    bind()
    try #require(try await runner.run(
      target,
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app,
      matchedWindowID: duringLookup ? 42 : nil
    ) == .succeeded)
    for fault in ["timeout", "userInput", "secure", "permissions", "session", "sleep"] {
      let old = try #require(tap)
      let prior = effects, dispatched = calls
      suspendLookup = duringLookup
      try press(old)
      if duringLookup { try await waitFor { release != nil } }
      switch fault {
      case "timeout": old.onDisruption(.timeout)
      case "userInput": old.onDisruption(.userInput)
      case "secure":
        secure = true
        notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        secure = false
      case "permissions":
        access = false
        if !duringLookup {
          try await waitFor { !keyboard.isRemapping }
          access = true
        }
      case "session":
        active = false
        notifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        active = true
        notifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
      default:
        notifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
      }
      if access { try await waitFor { runtime.isWorkflowHoldActive && tap !== old } }
      if duringLookup {
        release?.resume()
        release = nil
        try await waitFor { completed == dispatched + 1 }
        suspendLookup = false
        access = true
      }
      let expected = dispatched + (duringLookup ? 1 : 0)
      #expect(effects == prior && calls == expected, "\(fault) stale replay")
      let recovered = try #require(tap)
      let baseline = effects
      try press(recovered)
      try await waitFor { effects > baseline && completed == expected + 1 }
      #expect(effects == prior + 1 && calls == expected + 1, "\(fault) recovery")
    }
    #expect(lookups == (duringLookup ? 12 : 0) && effects == 7)
    #expect(try file.encoded() == bytes)
    #expect(document.file?.approvedImportedKeyboardRoutes(layout: layout) == routes)
  }
  #endif

  @Test func `busy repeat consumes rapid presses without queuing duplicate effects`() async throws {
    let file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: .current())["repeat"])
    let key = try #require(route.keys.first)
    let (keyboard, tap) = try playbackKeyboard(RepeatTestApplication())
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls: [String] = []
    keyboard.replace(
      from: try ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) }
    )
    for index in 0 ... 64 {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let result = tap.deliver(type: event.type, event: event)
        if down || index > 0 { try #require(result == nil) }
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == ["repeat"])
  }

  @Test func `repeat replays native previous space and window actions`() async throws {
    let options = #""allowRepeat":false,"#
    let repeatCommand = #"""
    {"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"repeat-step","name":"Repeat","enabled":true}}}
    """#
    let draft = try await imported([
      row("space", #"{"key":";","modifiers":["fn"]}"#, options: options),
      row("last", #"{"key":",","modifiers":["fn"]}"#, options: options),
      row("window", #"{"key":"]","modifiers":["fn"]}"#, options: options),
      row("app", #"{"key":"]","modifiers":["@","fn"]}"#, options: options),
      row("repeat", #"{"key":".","modifiers":["fn"]}"#, command: repeatCommand, options: options),
    ])
    var file = try #require(draft.document.file)
    file.configurations[0].groups[0].rule = nil
    file.configurations[0].preferredImportedKeyboardGroupIDs = ["g"]
    let commands: [ConfigurationDocument.CommandRow.Content] = [
      .navigation(.previousSpace(wrap: true), metadata: .init(id: "space")),
      .navigation(.lastFocusedWindow(acrossSpaces: true), metadata: .init(id: "last")),
      .windowFocus(.init(kind: .moveFocusToPreviousWindowGlobal, meta: .init(id: "window"))),
      .windowFocus(.init(kind: .moveFocusToPreviousWindowFront, meta: .init(id: "app"))),
    ]
    for (index, content) in commands.enumerated() {
      let id = file.configurations[0].groups[0].workflows[index].id
      file.configurations[0].groups[0].workflows[index].commands = [.init(
        id: id,
        name: id,
        isEnabled: true,
        kind: nil,
        content: content
      )]
    }
    await file.migrateLegacyKeyboardTriggers()
    file.requiresActivationReview = false
    try await checkNativePreviousReplay(
      ConfigurationReader.parse(file.encoded()),
      ids: ["space", "last", "window", "app"],
      repeatID: "repeat"
    )
  }

  func checkNativePreviousReplay(_ document: ConfigurationDocument, ids: [String], repeatID: String) async throws {
    let file = try #require(document.file)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    let app = RepeatTestApplication()
    let (keyboard, tap) = try playbackKeyboard(app)
    var effects = [String](), calls = [String]()
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { false },
      recordAction: { action in
        switch action {
        case .space(.adjacent(.previous, wrap: true)): effects.append("space")
        case .lastFocusedWindow(acrossSpaces: true): effects.append("last")
        case .focus(.moveFocusToPreviousWindowGlobal): effects.append("window")
        case .focus(.moveFocusToPreviousWindowFront): effects.append("app")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
    runner.loadConfiguration(document)
    func dispatch(_ id: String, _ pid: pid_t, _ matched: NSRunningApplication?) async {
      let result = try? await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: pid),
        matchedApplication: matched
      )
      #expect(result == .succeeded, "\(id)")
      calls.append(id)
    }
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { await dispatch($0, $1, nil) },
      runMatchedMenu: { await dispatch($0, $1.processIdentifier, $1) }
    )
    for (id, expected) in zip(ids, ["space", "last", "window", "app"]) {
      effects.removeAll()
      for press in [id, repeatID, repeatID] {
        let key = try #require(routes[press]?.keys.first, "\(press): \(routes.keys.sorted())")
        let before = calls.count
        for down in [true, false] {
          let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
          event.flags = .init(rawValue: key.flags)
          event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
          let forwarded = tap.deliver(type: event.type, event: event)
          if down { #expect(forwarded == nil) }
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while calls.count == before, ContinuousClock.now < deadline { await Task.yield() }
        try #require(calls.count == before + 1 && calls.last == press)
      }
      #expect(effects == [expected, expected, expected])
    }
  }

  @Test func `repeat opens or dismisses one notification per press`() async throws {
    let file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    #expect(routes["repeat"] != nil)
    let app = RepeatTestApplication()
    var effects: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      secureInput: { false },
      recordAction: { action in
        switch action {
        case .notification(.dismissNotification): effects.append("dismiss")
        case .notification(.openNotification): effects.append("open")
        case .notification(.openNotificationDetails): effects.append("details")
        case .originalSystem(.fillAllOpenWindows): effects.append("fill")
        case .originalSystem(.minimizeAllOpenWindows): effects.append("minimize")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
    for id in ["open", "details", "repeat", "dismiss", "repeat", "repeat", "fill", "repeat", "minimize", "repeat"] {
      #expect(try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: id == "repeat" ? nil : app
      ) == .succeeded)
    }
    #expect(effects == [
      "open",
      "details",
      "open",
      "dismiss",
      "dismiss",
      "dismiss",
      "fill",
      "fill",
      "minimize",
      "minimize"
    ])
  }

  @Test(arguments: [false, true])
  func `global function leaves cannot arm an unowned prefix`(undated: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    var file = try await globalFunctionLeaves(directory: directory)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let app = try undated ? UndatedApp() : injectedKeyboardTarget()
    var effects: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        switch action {
        case .keyboardSequence: effects.append("leaf")
        case .notification(.dismissNotification): effects.append("dismiss")
        case .notification(.openNotification): effects.append("open")
        case .notification(.openNotificationDetails): effects.append("details")
        case .originalSystem(.fillAllOpenWindows): effects.append("fill")
        case .originalSystem(.minimizeAllOpenWindows): effects.append("minimize")
        case let .tidy(command):
          #expect(command.rules.map(\.tiling) == [.left, .right])
          effects.append("tidy")
        default: Issue.record("Unexpected action")
        }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    runner.loadConfiguration(approved)
    if !undated {
      var tap: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disrupted,
          operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
        )
      }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var modifier = SystemFunctionInput()
      modifier.rule = .init()
      try keyboard.startRemapping(remap: { event in
        do { return try modifier.route(event, eligible: true, emit: { _, _, _, _ in }) ?? true }
        catch { Issue.record(error); return false }
      }, forwardsContinuation: { modifier.forwardingContinuation }, finishMatch: { event, forwards in
        do { return try modifier.finishMatch(event, forwards: forwards, emit: { _, _, _, _ in }) }
        catch { Issue.record(error); return false }
      }, onDisruption: { _ in })
      var dispatched: [String] = []
      keyboard.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unpinned dispatch") },
        runMatchedMenu: { id, _ in dispatched.append(id) }
      )
      let sink = try #require(tap)
      func send(_ code: Int, down: Bool) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: down))
        event.flags = .maskNonCoalesced
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let output = sink.deliver(type: event.type, event: event)
        if code == kVK_Tab, !down {
          #expect(output?.type == .flagsChanged && output?
            .getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Function))
        } else {
          #expect(output == nil, "physical \(code), down \(down)")
        }
      }
      for (key, id) in [(kVK_Return, "open"), (kVK_ANSI_P, "details"), (kVK_ANSI_D, "dismiss")] {
        dispatched.removeAll()
        try send(kVK_Tab, down: true)
        for code in [kVK_Space, kVK_ANSI_N, key] {
          try send(code, down: true)
          try send(code, down: false)
        }
        try send(kVK_Tab, down: false)
        let deadline = ContinuousClock.now + .seconds(1)
        while dispatched.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(dispatched == [id])
      }
      try send(kVK_Tab, down: true)
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(kVK_Return), keyDown: down))
        event.flags = .maskNonCoalesced
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let forwarded = try #require(sink.deliver(type: event.type, event: event))
        #expect(forwarded.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_KeypadEnter)
        #expect(forwarded.flags.contains([.maskSecondaryFn, .maskNumericPad]))
      }
      try send(kVK_Tab, down: false)
    }
    let expected = undated ? ["fill", "minimize"] : ["leaf", "dismiss", "open", "details", "fill", "minimize"]
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("fill", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    if undated {
      #expect(try await runner.run(
        "minimize",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: UndatedApp()
      ) == .noOp)
    }
    for id in expected {
      _ = try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    }
    #expect(effects == expected)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(
        "tidy",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    }
    let tidyKeys = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["tidy"]?.keys)
    for window: CGWindowID in [0, 42] {
      let (input, sink) = try playbackKeyboard(app, buttonWindow: { _ in window })
      defer { input.stop(); input.stopRemapping() }
      input.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unpinned action") },
        runWindow: { id, target, captured in
          #expect(captured == 42 && target == app && id == "tidy")
          do {
            _ = try await runner.run(
              id,
              origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
              matchedApplication: target,
              matchedWindowID: captured
            )
          } catch { Issue.record(error) }
        }
      )
      for key in tidyKeys {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(sink.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(sink.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        event.type = .keyUp
        #expect(sink.deliver(type: .keyUp, event: event) == nil)
      }
      let deadline = ContinuousClock.now + .seconds(1)
      while window != 0, !effects.contains("tidy"), ContinuousClock.now < deadline { await Task.yield() }
      #expect(effects.filter { $0 == "tidy" }.count == (window == 0 ? 0 : 1))
    }
    if undated { return }
    var stale = file
    try stale.setWindowTidy(
      at: .init(configurationID: "c", groupID: "g", workflowID: "tidy"),
      commandID: "tidy",
      rules: [.init(bundleIdentifier: "org.example.One", tiling: .right)]
    )
    stale.requiresActivationReview = false
    #expect(stale.approvedImportedKeyboardRoutes(layout: layout)["tidy"] == nil)
    var posted: [CGEvent] = []
    let (keyboard, tap) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") }
    )
    let keys = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["edges"]?.keys)
    for (index, key) in keys.enumerated() {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      if index == keys.count - 1 {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
      }
      event.type = .keyUp
      #expect(tap.deliver(type: .keyUp, event: event) == nil)
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyUp])
    let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "edges" })
    try file.setCommandEnabled(
      true,
      commandID: "disabled",
      at: .init(configurationID: "c", groupID: "g", workflowID: "edges")
    )
    file.requiresActivationReview = false
    #expect(file.configurations[0].groups[0].workflows[index].commands.count == 2)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["edges"] == nil)
    #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["earlier"] == nil)
  }

  @Test func `scoped playback overrides a shared global leaf without releasing unavailable siblings`() async throws {
    let root = #"{"key":"m","modifiers":["fn"]}"#
    let chord = root + #",{"key":"j","modifiers":["fn"]}"#
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(chord)]}}},\#
    "meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let text = #"""
    {"textCommand":{"kind":{"insertText":{"_0":{"input":"ø","mode":"Typing","actions":[],"meta":{"id":"t",\#
    "name":"Letter","enabled":true}}}}}}
    """#
    let draft = try await imported([
      row(
        "scoped",
        chord,
        command: output.replacingOccurrences(of: #""j""#, with: #""a""#),
        options: #""allowRepeat":false,"#
      ),
      row("blocked", root + #",{"key":"x","modifiers":["fn"]}"#, command: #"{"futureCommand":{}}"#),
      row("leaf", chord, command: output),
      row("notIdentity", root + #",{"key":"v","modifiers":["fn"]}"#, command: output),
      row("owner", root + #",{"key":"z"}"#, command: text, options: #""allowRepeat":false,"#),
    ])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(3))
    file.configurations[0].groups[0].workflows.removeLast(3)
    file.configurations[0].groups[0].rule = .init(#"{"allowedBundleIdentifiers":["\#(scope)","org.example.Second"]}"#)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let leaf = try #require(routes["leaf"])
    #expect(routes["notIdentity"] == nil)
    #expect(leaf.usesPlaybackEdges && !leaf.matchesScope(scope))
    let local = try #require(routes["scoped"])
    #expect(local.guardedSharedPlayback == true && !local.usesPlaybackEdges)
    var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    let first = leaf.keys[0].signature, last = leaf.keys[1].signature
    let other = "org.example.Other"
    #expect(session
      .receiveDecision(first, at: .zero, frontmostBundleIdentifier: other, canRunWorkflow: { $0 == "leaf" })
      .disposition == .passThrough)
    for app in [other, scope, "org.example.Second"] {
      #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: app) == .partial)
      #expect(session
        .receive(last, at: .zero, frontmostBundleIdentifier: app) == .exact(app == other ? "leaf" : "scoped"))
    }
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation.first)
    #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    #expect(session.receive(blocked, at: .zero, frontmostBundleIdentifier: scope) == .unavailable)

    let app = try injectedKeyboardTarget()
    var posted: [CGEvent] = []
    let (keyboard, context) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") },
      runMatchedMenu: { _, _ in Issue.record("Unexpected queued playback") }
    )
    for (key, type, repeating) in [
      (first, CGEventType.keyDown, false),
      (first, .keyUp, false),
      (last, .keyDown, false),
      (last, .keyDown, true),
      (last, .keyUp, false)
    ] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.keyCode, keyDown: type == .keyDown))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      #expect(context.deliver(type: type, event: event) == nil)
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown, .keyUp, .keyUp])
    #expect(posted.map { $0.getIntegerValueField(.keyboardEventKeycode) } == (leaf.keys + leaf.keys + leaf.keys)
      .map { Int64($0.code) })
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    file.configurations[0].groups[1].workflows.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["leaf"] == nil)
  }

  @Test func `shared generated shortcut repeats only while its terminal key is held`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let output = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"h","modifiers":["$",\#
    "@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}
    """#
    let targets = [row("open", space + #",{"key":"g"}"#), row("other", space + #",{"key":"k"}"#)]
    let scoped = row("generated", space + #",{"key":"h"}"#, command: output)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global",\#
    "workflows":[\#(targets.joined(separator: ","))]},{"id":"s","name":"Scoped",\#
    "rule":{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]},"workflows":[\#(scoped)]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(source.utf8).write(to: url)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let updated = try await ConfigurationWriter.prepareEdit(in: draft) {
      try $0.importOriginalKeyboardTriggers(in: "s", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: updated.document).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["generated"])
    #expect(route.dispatchesRepeat == true)
    #expect(Set(route.allowedBundles) == [bundle, "org.example.Other"])
    let playback = try #require(route.generatedKeyboardSequence?.layoutPlayback)
    #expect(playback.keys == [.init(label: "h", modifiers: [.shift, .command])])

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [Command.KeyboardSequence] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      recordAction: { action in
        if case let .keyboardSequence(sequence) = action { deliveries.append(sequence) }
        else { Issue.record("Unexpected non-keyboard action") }
      },
      openEditor: {}
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    var completed = 0
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        #expect(id == "generated" && pid == app.processIdentifier)
        do {
          #expect(try await runner.run(id, origin: origin) == .succeeded)
          completed += 1
        } catch { Issue.record(error) }
      }
    )
    let context = try #require(tap)
    func send(
      _ type: CGEventType,
      _ key: ConfigurationFile.ImportedKeyboardRoute.Key,
      repeatDown: Bool = false
    ) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
      event.flags = CGEventFlags(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatDown ? 1 : 0)
      return context.deliver(type: type, event: event) == nil
    }
    func waitFor(_ count: Int) async {
      let deadline = ContinuousClock.now + .seconds(1)
      while completed < count, ContinuousClock.now < deadline { await Task.yield() }
      #expect(completed == count && deliveries.count == count)
      #expect(deliveries.allSatisfy { $0 == route.generatedKeyboardSequence })
    }
    let prefix = route.keys[0], leaf = route.keys[1]
    #expect(try send(.keyDown, prefix))
    #expect(try send(.keyUp, prefix))
    #expect(try send(.keyDown, leaf))
    await waitFor(1)
    #expect(try send(.keyDown, leaf, repeatDown: true))
    await waitFor(2)
    #expect(try send(.keyUp, leaf))
    _ = try send(.keyDown, leaf, repeatDown: true)
    await Task.yield()
    #expect(deliveries.count == 2)

    let edited = try await ConfigurationWriter.prepareEdit(in: approved) {
      $0.configurations[0].groups[1].workflows[0].trigger = nil
    }
    try #require(edited.document.file?.workflowForRun("generated").importedKeyboardRoute == route)
    runner.loadConfiguration(edited.document)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("generated", origin: origin) }
    #expect(deliveries.count == 2)
  }

  @Test(arguments: [
    "success",
    "miss",
    "expansion",
    "suffix",
    "option",
    "escape",
    "silent",
    "delay",
    "repeat",
    "concurrent",
    "stale"
  ])
  func `menu with a literal notification preserves the shell without authorizing it`(_ scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"m","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
    {"menuItem":{"name":"Example"}}]}}
    """#
    let literal = ["expansion": "$HOME", "option": "-n", "escape": #"\\n"#][scenario] ?? "sample text"
    let extra = scenario == "suffix" ? "; true" : ""
    let meta = scenario == "silent"
      ? ""
      : scenario == "delay" ? #","notification":"capsule","delay":1"# : #","notification":"capsule""#
    let script = #"""
    {"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo \"\#(literal)\"\#(extra)"}},\#
    "meta":{"id":"s","name":"Done","enabled":true\#(meta)}}}
    """#
    let commands = #"{"futureCommand":{"meta":{"id":"disabled","enabled":false}}},"# + menu + "," + script
    let execution = scenario == "concurrent" ? "concurrent" : "serial"
    let source = row(
      "w",
      #"{"key":"s","modifiers":["r@"]}"#,
      command: commands,
      options: scenario == "repeat" ? #""allowRepeat":true,"# : ""
    )
    .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
    let draft = try await imported([source], bundle: #require(app.bundleIdentifier))
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let original = file.configurations[0].groups[0].workflows[0]
    #expect(original.importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = file.approvedImportedKeyboardRoutes(layout: layout)["w"]
    guard ["success", "miss", "stale"].contains(scenario) else {
      #expect(route == nil)
      return
    }

    try #require(route?.menuNoticeDigest != nil)
    #expect(route?.dispatchesRepeat == nil)
    #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["w"])
    #expect(file.activationReview().workflowsRequiringInlineShellApproval.map(\.id) == ["w"])
    #expect(file.configurations[0].groups[0].workflows[0].commands.map { $0.legacyPayload?.source } == original.commands
      .map { $0.legacyPayload?.source })
    if scenario == "stale" {
      file.configurations[0].groups[0].workflows[0].commands[2].legacyPayload = nil
      #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
      return
    }
    var events: [SavedCommandNotification.Event] = []
    var picks = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      presentNotification: { _, event in events.append(event); return true },
      pickOriginalMenuBar: { command, target in
        #expect(command.namedPath == ["Edit", "Example"] && target == app)
        picks += 1
        return scenario == "success"
      },
      openEditor: {}
    )
    defer { runner.stop() }
    let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("w") }
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [String] = []
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected generic execution") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        captured.append(id)
      }
    )
    let key = try #require(route?.keys.first)
    for index in 0 ... 2 {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: index != 2))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: index == 1 ? 1 : 0)
      // Like an ordinary scoped menu, consume down and repeat but forward release.
      #expect((tap.deliver(type: event.type, event: event) != nil) == (index == 2))
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    try #require(captured == ["w"])
    let result = try await runner.run(
      captured[0],
      origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app
    )
    #expect(picks == 1 && result == (scenario == "success" ? .succeeded : .noOp))
    #expect(events == (scenario == "success" ? [.success("Done sample text")] : []))
  }

  @Test(arguments: [
    "pass",
    "owned",
    "different",
    "timed",
    "scoped",
    "repeat",
    "control",
    "controlTimed",
    "controlRetained",
    "controlLateDelay"
  ])
  func `duplicate global continuations never dispatch a standalone scoped menu`(_ scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let control = scenario.hasPrefix("control")
    let prefix = control ? #"{"key":"⇥","modifiers":["^"]},"# : #"{"key":"a","modifiers":["fn"]},"#
    let leaf = control ? #"{"key":"i","modifiers":["^"]}"# : #"{"key":"x","modifiers":["@"]}"#
    let unavailable = #"{"futureCommand":{}}"#
    let draft = try await imported([
      row("menu", leaf, command: menu, options: scenario == "repeat" ? "" : #""allowRepeat":false,"#),
      row("first", prefix + leaf),
      row(
        "last",
        (scenario == "different" ? space + "," : prefix) + leaf,
        command: unavailable,
        options: ["timed", "controlTimed"].contains(scenario) ? #""holdDuration":0.1,"# : #""allowRepeat":false,"#
      ),
      row(
        "sibling",
        prefix + #"{"key":"z","modifiers":["fn"]}"#,
        options: scenario == "controlRetained" ? #""keepLastPartialMatch":true,"# : control ? #""holdDuration":0.1,"# :
          ""
      ),
    ], bundle: bundle)
    var file = try #require(draft.document.file)
    var global = Array(file.configurations[0].groups[0].workflows.dropFirst())
    file.configurations[0].groups[0].workflows.removeLast(3)
    if control, scenario != "controlLateDelay" { global.insert(global.removeLast(), at: 1) }
    if scenario == "scoped" { file.configurations[0].groups[0].workflows.append(global.removeLast()) }
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: global
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    if scenario == "owned" { try file.importOriginalKeyboardTriggers(in: "global", layout: layout) }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    guard scenario == "pass" || scenario == "owned" || scenario == "control" else {
      #expect(routes["menu"] == nil)
      return
    }

    let route = try #require(routes["menu"])
    #expect(route.allowedBundles == [bundle] && !route.matchesScope("org.example.Outside"))
    #expect(routes["first"] == nil && routes["last"] == nil)
    #expect((routes["sibling"] != nil) == (scenario == "owned"))
    let keys = try #require(route.guardedIncomingPaths?.first)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [String] = []
    try keyboard.replace(
      from: ConfigurationReader.parse(JSONEncoder().encode(file)),
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected dispatch") },
      runMatchedMenu: { id, _ in captured.append(id) }
    )
    for (index, key) in (keys + [keys[1]]).enumerated() {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
        #expect((tap.deliver(type: event.type, event: event) == nil) == (index == 2 || scenario == "owned"))
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while captured.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(captured == ["menu"])
  }

  @Test(arguments: [1, 2, 3])
  func `scoped menu dispatch preserves ownership of its exact path`(strokes: Int) async throws {
    let sequence = strokes > 1
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let menu = #"""
    {"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},\#
    {"menuItem":{"name":"Close"}}]}}
    """#
    let prefix = #"{"key":"a","modifiers":["fn"]},"#
    let leaf = #"{"key":"x","modifiers":["fn"]}"#
    let targets = [row("open", prefix + leaf), row("other", prefix + #"{"key":"z","modifiers":["fn"]}"#)]
    let reserved = row("reserved", prefix + leaf, command: menu)
    let menuPath = switch strokes {
    case 3: prefix + #"{"key":"-"},"# + leaf
    case 2: prefix + leaf
    default: leaf
    }
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Global",\#
    "workflows":[\#(targets.joined(separator: ","))]},{"id":"s","name":"Scoped",\#
    "rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[\#(row("menu", menuPath, command: menu))]},\#
    {"id":"r","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[\#(reserved)]}]}]
    """#
    try Data(source.utf8).write(to: url)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    try file.importOriginalKeyboardTriggers(in: "s", layout: layout)
    let draft = try ConfigurationReader.parse(JSONEncoder().encode(file))
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft).document
    file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let open = try #require(routes["open"])
    #expect(open.claimsSharedPrefix == true)
    let menuRoute = try #require(routes["menu"])
    #expect(menuRoute.requiredSharedContinuations == (sequence ? nil : ["open"]))
    #expect(menuRoute.allowedBundles == [bundle])
    #expect(menuRoute.keys.count == strokes)
    var rules: [KeyboardTriggers.Rule] = []
    _ = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    var matcher = KeyboardActivation.MatchingSession(rules: rules)
    #expect(matcher.decide(open.keys[0].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle)
      .match == .partial)
    if strokes == 3 {
      #expect(matcher.decide(menuRoute.keys[1].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle)
        .match == .partial)
    }
    #expect(matcher.decide(open.keys[1].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle)
      .match == .exact(sequence ? "menu" : "open"))
    matcher.reset()
    #expect(matcher.decide(open.keys[0].signature, at: .zero, pid: app.processIdentifier, bundleID: "org.example.Other")
      .match == .noMatch)

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [String] = []
    func bind() {
      keyboard.replace(
        from: approved,
        activeModeID: nil,
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { id, _ in deliveries.append(id) },
        runMatchedMenu: { id, target in
          #expect(target == app)
          deliveries.append(id)
        }
      )
    }
    bind()
    let context = try #require(tap)
    func press(_ key: ConfigurationFile.ImportedKeyboardRoute.Key, repeatDown: Bool = false) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = CGEventFlags(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(app.processIdentifier))
      #expect(context.deliver(type: .keyDown, event: event) == nil, "\(key.display) must be consumed")
      if repeatDown {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(context.deliver(type: .keyDown, event: event) == nil)
      }
      event.type = .keyUp
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      _ = context.deliver(type: .keyUp, event: event)
    }
    func waitFor(_ count: Int) async {
      let deadline = ContinuousClock.now + .seconds(1)
      while deliveries.count < count, ContinuousClock.now < deadline { await Task.yield() }
    }
    try press(open.keys[0])
    if strokes == 3 { try press(menuRoute.keys[1]) }
    try press(open.keys[1], repeatDown: sequence)
    await waitFor(1)
    if sequence {
      #expect(deliveries == ["menu"])
    } else {
      #expect(deliveries == ["open"])
      bind()
      try press(open.keys[1], repeatDown: true)
      await waitFor(2)
      #expect(deliveries == ["open", "menu"])
    }

    file.configurations[0].groups[sequence ? 1 : 0].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["menu"] == nil)
  }

  @Test func `reviewed HTTPS sequence retains its notification and exact browser`() async throws {
    let browser = #"""
    {"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari",\#
    "path":"/Applications/Safari.app"}
    """#
    let path = "https://example.invalid/a%2Fb?q=x+y#anchor"
    let command = #"""
    {"openCommand":{"application":\#(browser),"path":"\#(path)","meta":{"id":"open","enabled":true,"name":"Example",\#
    "notification":"capsule"}}}
    """#
    let fixture = row("web", #"{"key":"l","modifiers":["fn"]},{"key":"j"}"#, command: command)
    let source = #"""
    [{"id":"config","name":"Example","groups":[{"id":"group","name":"Websites","workflows":[\#(fixture)]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["web"])
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: bundle).match == .partial)
    guard case let .exact(id) = session.keyDown(route.keys[1].signature, isRepeat: false, bundle: bundle).match else {
      Issue.record("Missing HTTPS sequence"); return
    }

    var events: [SavedCommandNotification.Event] = []
    var opened: [Command.Open] = []
    let runner = ServiceRunner(frontmostApplication: { app }, presentNotification: { _, event in
      events.append(event)
      return true
    }, openOriginalDestination: { command in
      opened.append(command)
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(opened.count == 1 && opened.first?.path == path && opened.first?.application?
      .path == "/Applications/Safari.app")
    #expect(opened.first?.application?.bundleIdentifier == "com.apple.Safari" && opened.first?.meta
      .notification == .capsule)
    #expect(events == [.success("Example")])

    let missing = source.replacingOccurrences(of: "/Applications/Safari.app", with: "/absent/Example.app")
    for rejected in [missing, source.replacingOccurrences(of: "capsule", with: "unknown")] {
      try Data(rejected.utf8).write(to: url)
      let blocked = try await ConfigurationWriter.prepareLegacyImport(from: url)
      #expect(blocked.document.file?.hasImportedKeyboardRoutes == false)
    }
  }

  @Test(arguments: [
    "javascript:alert(1)",
    "shell://run",
    "/bin/sh",
    "/System/Library/CoreServices/Finder.app",
    "file:///bin/sh"
  ])
  func `executable and custom destinations remain unbound`(path: String) async throws {
    let command = #"{"openCommand":{"path":"\#(path)","meta":{"id":"on","name":"On","enabled":true}}}"#
    let draft = try await imported([row("blocked", space, command: command, options: #""allowRepeat":false,"#)])
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test func `standalone hide never lends its scoped root to global application sequences`() async throws {
    let bundle = "com.apple.finder"
    let hide = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"hide""#)
    let draft = try await imported([
      row("hide", space, command: hide),
      row("first", space + #",{"key":"a"}"#),
      row("second", space + #",{"key":"b"}"#)
    ], bundle: bundle)
    var file = try #require(draft.document.file)
    let globals = Array(file.configurations[0].groups[0].workflows.suffix(2))
    file.configurations[0].groups[0].workflows.removeLast(2)
    file.configurations[0].groups.append(.init(
      id: "global",
      name: "Global",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: globals
    ))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "global", layout: layout)
    file.requiresActivationReview = false
    let before = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(before.count == 2 && before.values.allSatisfy { !$0.matchesScope(bundle) })
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "hide")
    var after = try file.previewOriginalKeyboardTrigger(at: address, layout: layout).file
    after.requiresActivationReview = false
    let routes = after.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["hide"]?.isStandaloneHide == true)
    #expect(routes.filter { $0.key != "hide" } == before)
  }

  @Test(arguments: ["exact", "incoming", "otherScope", "unmodified", "timed", "shadowed", "missing"])
  func `standalone hide requires exact app scope and separate review`(scenario: String) async throws {
    let bundle = "com.apple.finder"
    var command = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"hide""#)
    if scenario == "missing" {
      command = command.replacingOccurrences(
        of: "/System/Library/CoreServices/Finder.app",
        with: "/missing/Fixture.app"
      )
    }
    let keys = scenario == "unmodified" ? #"{"key":"x"}"# : #"{"key":"x","modifiers":["fn"]}"#
    var rows = [row("hide", keys, command: command, options: scenario == "timed" ? #""holdDuration":0.1,"# : "")]
    if scenario == "shadowed" { rows.append(row("later", keys, command: #"{"unknownCommand":{}}"#)) }
    if scenario == "incoming" { rows.append(row("incoming", space + "," + keys, command: #"{"unknownCommand":{}}"#)) }
    let draft = try await imported(rows, bundle: scenario == "otherScope" ? scope : bundle)
    var file = try #require(draft.document.file)
    if scenario == "incoming" {
      let incoming = file.configurations[0].groups[0].workflows.removeLast()
      file.configurations[0].groups.append(.init(
        id: "global",
        name: "Global",
        symbol: "",
        color: "",
        isEnabled: true,
        workflows: [incoming]
      ))
    }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "hide")
    #expect(try file.workflow(at: address).importedKeyboardRoute == nil)
    if scenario != "exact", scenario != "incoming" {
      #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["hide"] == nil)
      return
    }
    let preview = try file.previewOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let document = try ConfigurationReader.parse(preview.file.encoded())
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["hide"])
    #expect(route.keys.count == 1 && route.allowedBundles == [bundle] && route.application?.action == .hide)
    let app = RepeatTestApplication()
    app.bundle = bundle
    var effects = 0
    var secure = true
    let runner = ServiceRunner(frontmostApplication: { app }, secureInput: { secure }, recordAction: { action in
      guard case let .originalHide(saved) = action else { Issue.record("Unexpected action"); return }

      #expect(saved == route.application)
      effects += 1
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    #expect(try await runner.run("hide", origin: origin) == .noOp)
    #expect(try await runner.run("hide", origin: origin, matchedApplication: app) == .noOp)
    secure = false
    #expect(try await runner.run("hide", origin: origin, matchedApplication: RepeatTestApplication()) == .noOp)
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unpinned dispatch") },
      runMatchedMenu: { id, target in
        #expect(target == app)
        let outcome = try? await runner.run(id, origin: origin, matchedApplication: target)
        #expect(outcome == .succeeded)
      }
    )
    let incoming = route.guardedIncomingPaths?.first ?? []
    #expect(incoming.count == (scenario == "incoming" ? 2 : 0))
    for (index, key) in (incoming + route.keys).enumerated() {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let consumed = tap.deliver(type: event.type, event: event) == nil
        if down || index < incoming.count { #expect(consumed == (index == incoming.count)) }
      }
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while effects == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(effects == 1)
  }

  @Test func `scoped hide keeps its exact saved action and cannot open an absent application`() async throws {
    let front = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(front.bundleIdentifier)
    let command = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"hide""#)
    let keys = #"{"key":"a","modifiers":["fn"]},{"key":"c"}"#
    let draft = try await imported([row("hide", keys, command: command)], bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["hide"])
    let hide = try #require(route.application)
    #expect(hide.action == .hide && hide.modifiers.isEmpty && route.allowedBundles == [bundle])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: bundle).match == .partial)
    #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: bundle).match == .exact("hide"))
    let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
      guard case let .originalHide(saved) = action else { Issue.record("Unexpected action"); return }

      #expect(saved == hide)
    }, openEditor: { Issue.record("Unexpected launch") })
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner
      .run("hide", origin: .keyboardTrigger(processIdentifier: front.processIdentifier)) == .succeeded)
    #expect(!ServiceRunner.hideOriginal(hide, running: [], frontmost: front))
  }

  @Test func `approved saved focus keeps scope, mode conflicts and physical event semantics`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let kinds: [Command.WindowFocus.Kind] = [
      .moveFocusToPreviousWindowFront,
      .moveFocusToNextWindowGlobal,
      .moveFocusToNextWindow,
      .moveFocusToNextWindowCenter,
      .moveFocusToNextWindowUpperLeftQuarter
    ]
    let bindings = zip(kinds, ["g", "n", "s", "u", "c"]).map { kind, key in
      row(
        kind.rawValue,
        #"{"key":"\#(key)","modifiers":["fn"]}"#,
        command: #"""
        {"windowFocusCommand":{"kind":"\#(kind.rawValue)","meta":{"id":"step","name":"Focus","enabled":true}}}
        """#
      )
    }
    let mode = #"{"id":"mode","name":"Test","isEnabled":true}"#
    let toggle = #"""
    {"id":"toggle","name":"Toggle","commands":[{"builtInCommand":{"kind":{"userMode":{"action":"toggle",\#
    "mode":\#(mode)}},"meta":{"id":"toggle","name":"Toggle","enabled":true}}}]}
    """#
    let blocked = bindings[0]
      .replacingOccurrences(of: #""id":"moveFocusToPreviousWindowFront""#, with: #""id":"blocked""#)
      .replacingOccurrences(of: #""key":"g""#, with: #""key":"x""#)
    let source = """
    [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"g","name":"Apps","rule":{"allowedBundleIdentifiers":["\(bundle)","org.example.Other"]},
     "workflows":[\(bindings.joined(separator: ",")),\(blocked)]},
    {"id":"m","name":"Conditional","userModes":[\(mode)],"workflows":\
    [\(blocked.replacingOccurrences(of: "\"id\":\"blocked\"", with: "\"id\":\"conditional\""))]},
    {"id":"toggle","name":"Modes","workflows":[\(toggle)]}]}]
    """
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == Set(kinds.map(\.rawValue)))
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    var calls: [ServiceWindowCommands.SavedFocus] = []
    var raised: [CGWindowID] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      runOriginalWindowFocus: { selection, source in
        #expect(source == app)
        calls.append(selection)
        if case let .cycle(kind) = selection {
          let rows = [(1, 10, 400), (4, 20, 400), (2, 20, 200), (3, 10, 400)].map { id, owner, width in
            WindowFocus.SpaceRing.Window(
              id: UInt32(id),
              owner: Int32(owner),
              frame: CGRect(x: 0, y: id, width: width, height: 300)
            )
          }
          let selected: CGWindowID?
          switch kind {
          case .moveFocusToPreviousWindowFront:
            return try Operation.Cycle.run(
              .previous(nil), in: 10, isAppActive: { true }, focusedWindow: { 1 as CGWindowID },
              windows: { rows.map(\.id) }, candidates: { $0.map(Optional.some) },
              onScreenOwners: { Dictionary(uniqueKeysWithValues: rows.map { ($0.id, [$0.owner]) }) },
              raise: { raised.append($0) },
            ) != nil
          case .moveFocusToNextWindowGlobal:
            var ring = WindowFocus.SpaceRing()
            ring.update(rows)
            ring.observeFocus(windowID: 1, owner: 10)
            selected = ring.select(.next)?.id
          case .moveFocusToNextWindow:
            var ring = WindowFocus.StageRing()
            ring.observe(.init(windowID: 1, owner: 10), in: rows, scope: .stage)
            selected = ring.select(.next)
          default: return false
          }
          guard let id = selected else { return false }

          return try Operation.RaiseVerifiedWindow.run(
            id: id,
            windows: { rows },
            identity: { $0.id },
            isCurrent: { true },
            raise: { raised.append($0.id) }
          ) == .raised
        }
        return true
      },
      openEditor: { Issue.record("Unexpected editor launch") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(draft.document)
    let origin = app.processIdentifier
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) {
      try await runner.run(kinds[0].rawValue, origin: .keyboardTrigger(processIdentifier: origin))
    }
    runner.loadConfiguration(approved)
    for enabled in [false, true] {
      if enabled { #expect(try await runner.run("toggle") == .succeeded) }
      #expect(runner.legacyUserModes.enabledModes.isEmpty != enabled)
      for kind in kinds {
        let key = try #require(routes[kind.rawValue]?.keys.first?.signature)
        for allowed in [bundle, "org.example.Other"] {
          #expect(session.keyDown(key, isRepeat: false, bundle: allowed).match == .exact(kind.rawValue))
          #expect(session.keyDown(key, isRepeat: true, bundle: allowed).disposition == .suppress)
          session.keyUp()
          #expect(session.keyDown(key, isRepeat: false, bundle: "org.example.Unrelated").disposition == .passThrough)
        }
        #expect(try await runner.run(kind.rawValue, origin: .keyboardTrigger(processIdentifier: -1)) == .noOp)
        #expect(try await runner.run(kind.rawValue, origin: .keyboardTrigger(processIdentifier: origin)) == .succeeded)
      }
    }
    let expected: [ServiceWindowCommands.SavedFocus] = [
      .cycle(.moveFocusToPreviousWindowFront), .cycle(.moveFocusToNextWindowGlobal), .cycle(.moveFocusToNextWindow),
      .center, .quarter(.topLeft),
    ]
    #expect(calls == expected + expected)
    #expect(raised == [3, 2, 4, 3, 2, 4])
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_FOCUS_REVIEWED_COPY"] != nil))
  func `compare original focus markers on a full retained configuration`() async throws {
    let source = try #require(ProcessInfo.processInfo.environment["KC_FOCUS_REVIEWED_COPY"])
    let before = try #require(ConfigurationReader.load(from: URL(fileURLWithPath: source)).file)
    var file = before
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let baseline = before.approvedImportedKeyboardRoutes(layout: layout)
    let candidates = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    var added: [String: ConfigurationFile.ImportedKeyboardRoute] = [:]
    for group in file.configurations[0].groups.indices {
      for index in file.configurations[0].groups[group].workflows.indices {
        let row = file.configurations[0].groups[group].workflows[index]
        guard row.importedKeyboardRoute == nil, row.importedOriginalWindowFocus != nil,
              let route = candidates[row.id] else { continue }

        file.configurations[0].groups[group].workflows[index].importedKeyboardRoute = route
        added[row.id] = route
      }
    }
    let after = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(!added.isEmpty)
    #expect(after == baseline.merging(added) { first, _ in first })
    print("Baseline route IDs: \(baseline.keys.sorted().joined(separator: ","))")
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    for (id, route) in added {
      let key = try #require(route.keys.first?.signature)
      for bundle in route.allowedBundles.isEmpty ? ["org.example.Unlisted"] : route.allowedBundles {
        #expect(session.keyDown(key, isRepeat: false, bundle: bundle).match == .exact(id))
        #expect(session.keyDown(key, isRepeat: true, bundle: bundle).disposition == .suppress)
        session.keyUp()
      }
      for bundle in route.excludedBundleIdentifiers ?? [] {
        #expect(session.keyDown(key, isRepeat: false, bundle: bundle).match != .exact(id))
        session.keyUp()
      }
    }
    if let export = ProcessInfo.processInfo.environment["KC_FOCUS_LEGACY_COPY"] {
      let fresh = try await ConfigurationWriter.prepareLegacyImport(from: URL(fileURLWithPath: export))
      #expect(fresh.requiresSeparateActivationReview)
      let workflows = try #require(fresh.document.file).configurations.flatMap(\.groups).flatMap(\.workflows)
      for id in added.keys {
        let original = try #require(workflows.first { $0.id == id })
        let reviewed = try file.workflowForRun(id)
        #expect(original.trigger?.source == reviewed.trigger?.source)
        #expect(original.importedOriginalWindowFocus == reviewed.importedOriginalWindowFocus)
      }
    }
    let json = try JSONEncoder().encode(added)
    print("Focus route additions: \(String(decoding: json, as: UTF8.self))")
  }

  @Test func `serial keystrokes without a saved delivery target stay unbound`() async throws {
    func tap(_ id: String, _ key: String, delay: Int) -> String {
      #"""
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(key)",\#
      "modifiers":["@"]}]}}},"meta":{"id":"\#(id)","name":"","delay":\#(delay),"enabled":true}}}
      """#
    }
    let commands = tap("first", "n", delay: 50) + "," + tap("second", "a", delay: 0)
    let binding = #"""
    {"id":"serial","name":"Two steps","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":\#
    "d"}],"allowRepeat":false}},"commands":[\#(commands)]}
    """#
    let draft = try await imported([binding, row("other", #"{"key":"g","modifiers":["@"]}"#)])
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let saved = try file.workflowForRun("serial")
    guard case let .steps(steps) = file.executionSupport(for: saved) else {
      Issue.record("Ordinary saved commands must survive import")
      return
    }

    #expect(steps.count == 2 && saved.execution == "serial")
    #expect(saved.importedKeyboardRoute == nil)
    #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["other"])
    let signature = try #require(KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      .signature(for: .init(key: "d")))
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: scope).disposition == .passThrough)
    session.reset()
    #expect(session.keyDown(signature, isRepeat: true, bundle: scope).disposition == .passThrough)
    session.keyUp()
    #expect(!session.hasPendingPrefix)

    let runner = ServiceRunner(hasAccessibility: { true }, canPost: { false }, recordAction: { _ in
      Issue.record("Ungranted or unbound playback reached dispatch")
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("serial", origin: .keyboardTrigger(processIdentifier: getpid()))
    }
    await #expect(throws: ServiceIPC.Failure.accessibilityRequired) { try await runner.run("serial") }
  }

  /// Optional read-only migration witness for a private v3 export and its corresponding reviewed v4 copy.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_TEST_V3_EXPORT"] != nil))
  func `measure keyboard migration against a retained import`() async throws {
    let env = ProcessInfo.processInfo.environment
    let source = try #require(env["KC_TEST_V3_EXPORT"])
    let previous = try #require(env["KC_TEST_REVIEWED_IMPORT"])
    let before = try #require(ConfigurationReader.load(from: URL(fileURLWithPath: previous)).file)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: URL(fileURLWithPath: source))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let after = try #require(approved.file)
    func rows(_ file: ConfigurationFile) -> [ConfigurationDocument.Workflow] { file.configurations.flatMap(\.groups)
      .flatMap(\.workflows) }
    let old = rows(before), new = rows(after)
    #expect(old.map(\.id) == new.map(\.id))
    #expect(zip(old, new).allSatisfy { $0.trigger?.source == $1.trigger?.source })
    let beforeReview = before.activationReview(), afterReview = after.activationReview()
    #expect(beforeReview.workflowsRequiringInlineShellApproval.map(\.id) == afterReview
      .workflowsRequiringInlineShellApproval.map(\.id))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let baseline = Set(before.keyboardActivations().filter { $0.originalKey != nil }.map(\.workflowID))
      .union(before.approvedImportedKeyboardRoutes(layout: layout).keys)
    let routes = after.approvedImportedKeyboardRoutes(layout: layout)
    func recognized(_ workflow: ConfigurationDocument.Workflow) -> Bool {
      guard let trigger = workflow.trigger,
            let fields = (try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8))) as? [String: Any]
      else { return false }

      return fields["keyboardShortcuts"] != nil
    }
    let enabled = after.configurations.flatMap(\.groups).filter(\.isEnabled).flatMap(\.workflows).filter(\.isEnabled)
      .filter(recognized)
    #expect(baseline.isSubset(of: Set(routes.keys)))
    #expect(Set(routes.keys) == Set(new.filter { $0.importedKeyboardRoute != nil }.map(\.id)))
    print(
      """
      Keyboard import: rows=\(new.count) recognized=\(new.filter(recognized).count) enabledRecognized=\(enabled.count) \
      originalBefore=\(baseline.count) migrated=\(routes.count) enabledBlocked=\(enabled.count - routes.count) \
      newOriginalRoutes=\(Set(routes.keys).subtracting(baseline).count) \
      sequences=\(routes.values.filter { $0.keys.count > 1 }.count)
      """
    )
  }
}
