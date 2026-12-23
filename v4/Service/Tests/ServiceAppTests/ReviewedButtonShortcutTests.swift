import AppKit
import Configuration
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
@Test(
  arguments: [false, true],
  [
    "success", "existing", "menuMiss", "missing", "repeat", "stale", "wrongRole", "focus",
    "secureBeforeMenu", "secureAfterMenu",
  ],
)
func `reviewed menu presses only a new attached sheet target`(radio: Bool, scenario: String) async throws {
  let app = try injectedKeyboardTarget()
  let (role, url) = try writeSheetButton(app: app, radio: radio, scenario: scenario)
  defer { try? FileManager.default.removeItem(at: url) }
  var file = try #require(await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  #expect(!file.hasImportedKeyboardRoutes)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
  file.requiresActivationReview = false
  let routes = file.approvedImportedKeyboardRoutes(layout: layout)
  if ["repeat", "wrongRole"].contains(scenario) {
    #expect(routes.isEmpty)
    return
  }
  let route = try #require(routes["w"])
  #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["w"])
  #expect(route.sheetHandoff?.button.value == "Sample" && route.dispatchesRepeat == nil)
  #expect(route.sheetHandoff?.button.predicateID == "p")
  #expect(file.configurations[0].groups[0].workflows[0].commands.allSatisfy { $0.legacyPayload == nil })
  #expect(route.prefixHoldMilliseconds == (radio ? 57 : nil))
  if scenario == "stale" {
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    try file.setUIElementButton(at: address, commandID: "b", role: radio ? .radioButton : .button,
                                property: .description, value: "Changed")
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
    return
  }
  try await verifySheet(app: app, role: role, scenario: scenario, file: file, route: route)
}

@MainActor private func verifySheet(
  app: NSRunningApplication, role: String, scenario: String, file: ConfigurationFile,
  route: ConfigurationFile.ImportedKeyboardRoute,
) async throws {
  let radio = route.prefixHoldMilliseconds != nil
  var events: [String] = []
  var focused = true
  var secure = false
  let runner = ServiceRunner(
    frontmostApplication: { focused ? app : nil }, hasAccessibility: { true },
    sheetFree: { pid, window in
      #expect(pid == app.processIdentifier && window == 42)
      events.append("check")
      secure = scenario == "secureBeforeMenu"
      return scenario != "existing"
    }, pressSheetButton: { command, target, window in
      #expect(target == app && window == 42 && command.role.rawValue == role)
      events.append("sheet")
      return scenario != "missing"
    }, pressButton: { _, _, _, _ in Issue.record("Window fallback"); return false },
    pickOriginalMenuBar: { menu, target in
      #expect(target == app && menu.meta.delay == (radio ? nil : 10))
      events.append("menu")
      secure = scenario == "secureAfterMenu"
      if scenario == "focus" { focused = false }
      return scenario != "menuMiss"
    }, secureInput: { secure }, openEditor: { Issue.record("Unexpected editor") },
  )
  defer { runner.stop() }
  let document = try ConfigurationReader.parse(JSONEncoder().encode(file))
  runner.loadConfiguration(document)
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("w") }
  await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
    try await runner.run("w", origin: origin, matchedApplication: app)
  }
  if scenario == "success" {
    try await pressSheet(app: app, runner: runner, document: document, route: route, events: { events })
  } else {
    await #expect(throws: ServiceIPC.Failure.workflowFailed) {
      try await runner.run("w", origin: origin, matchedApplication: app, matchedWindowID: 42)
    }
  }
  switch scenario {
  case "existing", "secureBeforeMenu": #expect(events == ["check"])
  case "menuMiss", "focus", "secureAfterMenu": #expect(events == ["check", "menu"])
  default: #expect(events == ["check", "menu", "sheet"])
  }
}

@MainActor private func pressSheet(
  app: NSRunningApplication, runner: ServiceRunner, document: ConfigurationDocument,
  route: ConfigurationFile.ImportedKeyboardRoute, events: () -> [String],
) async throws {
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  let (input, sink) = try LegacyKeyboardMigrationTests().playbackKeyboard(app, buttonWindow: { _ in 42 })
  defer { input.stop(); input.stopRemapping() }
  input.replace(
    from: document,
    activeModeID: nil,
    pressPeek: { _, _ in nil },
    releasePeek: { _, _ in },
    run: { _, _ in Issue.record("Unpinned action") },
    runWindow: { id, target, window in
      do {
        #expect(try await runner.run(
          id,
          origin: origin,
          matchedApplication: target,
          matchedWindowID: window,
        ) == .succeeded)
      } catch { Issue.record(error) }
    },
  )
  for (index, key) in route.keys.enumerated() {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(sink.deliver(type: .keyDown, event: event) == nil)
    if route.prefixHoldMilliseconds != nil, index == 0 { try await Task.sleep(for: .milliseconds(80)) }
  }
  for key in route.keys.reversed() {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: false))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(sink.deliver(type: .keyUp, event: event) == nil)
  }
  let deadline = ContinuousClock.now + .seconds(1)
  while events().last != "sheet", ContinuousClock.now < deadline { await Task.yield() }
}

@MainActor private func writeSheetButton(
  app: NSRunningApplication,
  radio: Bool,
  scenario: String,
) throws -> (String, URL) {
  let bundle = try #require(app.bundleIdentifier)
  let keys = radio
    ? #"{"key":"Space","modifiers":["^"]},{"key":"u","modifiers":["^"]}"#
    : #"{"key":"g","modifiers":["@"]}"#
  let hold = radio ? #""holdDuration":0.05,"keepLastPartialMatch":true,"# : ""
  let delay = radio ? "" : #""delay":10,"#
  let role = radio != (scenario == "wrongRole") ? "radioButton" : "button"
  let source = """
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","rule":{"allowedBundleIdentifiers":["\(bundle)"]},"workflows":[
    {"id":"w","name":"W","execution":"\(radio ? "concurrent" : "serial")","commands":[
      {"menuBarCommand":{"meta":{\(delay)"id":"m","enabled":true,"name":""},"tokens":[{"menuItem":{"name":"View"}},\
  {"menuItem":{"name":"Options…"}}]}},
      {"uiElementCommand":{"predicates":[{"id":"p","kind":"\(role)","compare":{"equals":{}},\
  "properties":["description"],"value":"Sample"}],"meta":{"id":"b","name":"","enabled":true}}}
    ],"trigger":{"keyboardShortcuts":{\(hold)"allowRepeat":\(scenario == "repeat"),"shortcuts":[\(keys)]}}}
  ]}]}]
  """
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  return (role, url)
}

@MainActor
@Test(arguments: ["success", "missing", "changed", "failed", "concurrent", "repeat", "delay", "stale"])
func `reviewed serial buttons require both predicates and the original window`(scenario: String) async throws {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid() && $0.bundleIdentifier != nil
  })
  let bundle = try #require(app.bundleIdentifier)
  let launch = try #require(app.launchDate)
  let first = #"""
  {"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},"properties":["description"],\#
  "value":"Tools"}],"meta":{"id":"open","name":"","enabled":true,"delay":\#(scenario == "delay" ? 501 : 50)}}}
  """#
  let second = #"""
  {"uiElementCommand":{"predicates":[{"id":"q","kind":"*","compare":{"equals":{}},"properties":["identifier"],\#
  "value":"fixture-item"}],"meta":{"id":"pick","name":"","enabled":true}}}
  """#
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
  "workflows":[{"id":"w","name":"W","execution":"\#(scenario == "concurrent" ? "concurrent" : "serial")",\#
  "commands":[\#(first),\#(second)],"trigger":{"keyboardShortcuts":{"allowRepeat":\#(scenario == "repeat"),\#
  "shortcuts":[{"key":"o","modifiers":["@"]}]}}}]}]}]
  """#
  try await verifySerialButtons(app: app, launch: launch, source: source, scenario: scenario)
}

@MainActor private func verifySerialButtons(
  app: NSRunningApplication, launch: Date, source: String, scenario: String,
) async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  #expect(draft.file?.hasImportedKeyboardRoutes == false)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  var file = try #require(draft.file)
  try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
  if ["concurrent", "repeat", "delay"].contains(scenario) {
    #expect(!file.hasImportedKeyboardRoutes)
    return
  }
  file.requiresActivationReview = false
  let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["w"])
  #expect(route.reviewedButton?.meta.delay == 50 && route.followUpButton?.value == "fixture-item")
  #expect(route.reviewedButton?.predicateID == "p" && route.followUpButton?.predicateID == "q")
  #expect(route.dispatchesRepeat != true)
  if scenario == "stale" {
    try file.setUIElementButton(
      at: .init(configurationID: "c", groupID: "g", workflowID: "w"), commandID: "pick",
      role: .wildcard, property: .identifier, value: "changed",
    )
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
    return
  }
  var presses: [String] = []
  let runner = ServiceRunner(
    frontmostApplication: { app }, hasAccessibility: { true },
    focusedButtonWindow: { target in
      .init(id: scenario == "changed" && !presses.isEmpty ? 43 : 42, pid: target.processIdentifier, launchDate: launch)
    },
    pressButton: { command, target, window, _ in
      #expect(target == app && window == 42)
      presses.append(command.value)
      return scenario != "failed" && !(scenario == "missing" && presses.count == 2)
    },
    openEditor: { Issue.record("Unexpected editor launch") },
  )
  try runner.loadConfiguration(ConfigurationReader.parse(JSONEncoder().encode(file)))
  defer { runner.stop() }
  let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
  if scenario == "success" {
    #expect(try await runner.run("w", origin: origin, matchedApplication: app, matchedWindowID: 42) == .succeeded)
  } else {
    await #expect(throws: ServiceIPC.Failure.workflowFailed) {
      try await runner.run("w", origin: origin, matchedApplication: app, matchedWindowID: 42)
    }
  }
  #expect(presses == (["failed", "changed"].contains(scenario) ? ["Tools"] : ["Tools", "fixture-item"]))
}

@MainActor
@Test(arguments: ["button", "staticText", "sidebar", "visibleSidebarRows", "sidebarVisibleFirst"])
func `reviewed scoped button shortcut presses only its captured window`(kind: String) async throws {
  let staticText = kind != "button"
  let (app, url) = try writeScopedButton(staticText: staticText)
  defer { try? FileManager.default.removeItem(at: url) }
  let approved = try await approveScopedButton(url: url, kind: kind)
  let state = ButtonPress()
  defer { state.blocked?.resume() }
  let runner = try state.makeRunner(app, kind: kind)
  runner.loadConfiguration(approved)
  defer { runner.stop() }
  try await state.verify(runner, app: app, kind: kind)
}

@MainActor private final class ButtonPress {
  let windowID: CGWindowID = 42
  var presses = 0
  var postingAllowed = false
  var blocked: CheckedContinuation<Void, Never>?
  func makeRunner(_ app: NSRunningApplication, kind: String) throws -> ServiceRunner {
    let staticText = kind != "button"
    let launchDate = try #require(app.launchDate)
    var stall = kind == "sidebar"
    return ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { [self] in postingAllowed },
      focusedButtonWindow: { [self] target in
        .init(id: windowID, pid: target.processIdentifier, launchDate: launchDate)
      },
      pressButton: { [self] command, target, expected, search in
        #expect((command.role == .staticText) == staticText)
        #expect((command.searchScope == .sidebar) == (kind == "sidebar"))
        #expect((command.searchScope == .visibleSidebarRows) == (kind == "visibleSidebarRows"))
        #expect((command.searchScope == .sidebarVisibleFirst) == (kind == "sidebarVisibleFirst"))
        #expect(command.preferredSidebarRow == (kind == "sidebarVisibleFirst" ? 3 : nil))
        if stall {
          stall = false
          await withCheckedContinuation { blocked = $0 }
          #expect(search?.claim() == false)
          try Task.checkCancellation()
        }
        #expect((search?.claim() == true) == staticText)
        #expect(target == app)
        #expect(expected == windowID)
        presses += 1
        return true
      },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
  }

  func verify(_ runner: ServiceRunner, app: NSRunningApplication, kind: String) async throws {
    if kind != "button" {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) {
        try await runner.run(
          "w",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          matchedApplication: app,
          matchedWindowID: windowID,
        )
      }
      postingAllowed = true
    }
    await #expect(throws: ServiceIPC.Failure.workflowFailed) {
      try await runner.run(
        "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app, matchedWindowID: windowID + 1,
      )
    }
    #expect(presses == 0)
    let lookup = Task { [self] in
      if kind == "sidebar" {
        _ = try? await runner.run(
          "w",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          matchedApplication: app,
          matchedWindowID: windowID,
        )
      }
    }
    if kind == "sidebar" {
      let deadline = ContinuousClock.now + .seconds(1)
      while blocked == nil, ContinuousClock.now < deadline { await Task.yield() }
      try #require(blocked != nil)
      #expect(runner.canRunKeyboardShell)
    }
    #expect(try await runner.run(
      "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
      matchedApplication: app, matchedWindowID: windowID,
    ) == .succeeded)
    blocked?.resume()
    blocked = nil
    await lookup.value
    #expect(presses == 1)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run(
        "w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app,
      )
    }
    #expect(presses == 1)
  }
}

@MainActor private func writeScopedButton(
  staticText: Bool,
) throws -> (NSRunningApplication, URL) {
  let app = try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && !$0.isTerminated && $0.processIdentifier != getpid() && $0.bundleIdentifier != nil
  })
  let button = #"""
  {"uiElementCommand":{"predicates":[{"id":"p","kind":"\#(staticText ? "staticText" : "button")",\#
  "compare":{"equals":{}},"properties":["\#(staticText ? "value" : "identifier")"],"value":"fixture-button"}],\#
  "meta":{"id":"press","name":"Press","enabled":true}}}
  """#
  let bundle = try #require(app.bundleIdentifier)
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},\#
  "workflows":[{"id":"w","name":"W","commands":[\#(button)],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"o",\#
  "modifiers":["$"]}]}}}]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  return (app, url)
}

@MainActor private func approveScopedButton(
  url: URL,
  kind: String,
) async throws -> ConfigurationDocument {
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  #expect(draft.file?.hasImportedKeyboardRoutes == false)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let pending = try await ConfigurationWriter.prepareEdit(in: draft) {
    try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
  }.document
  var approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  if kind == "sidebar" || kind == "visibleSidebarRows" || kind == "sidebarVisibleFirst" {
    let position = kind == "sidebarVisibleFirst" ? #""preferredSidebarRow":3,"# : ""
    let jsonData = try JSONEncoder().encode(approved.file)
    let json = try #require(String(data: jsonData, encoding: .utf8))
      .replacingOccurrences(
        of: #""reviewedButton":{"#,
        with: #""reviewedButton":{\#(position)"searchScope":"\#(kind)","#,
      )
    approved = try ConfigurationReader.parse(Data(json.utf8))
  }
  return approved
}
