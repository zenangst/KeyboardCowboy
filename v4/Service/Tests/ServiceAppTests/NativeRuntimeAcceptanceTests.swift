#if DEBUG
import AppKit
import Carbon
import Commands
@testable import Configuration
import CryptoKit
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct NativeRuntimeAcceptanceTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `daily scoped shortcuts match only in their saved applications`() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    var file = try #require(ConfigurationReader.load(from: URL(filePath: path)).file)
    try #require(file.schemaVersion == ConfigurationFile.nativeVersion && file.requiresActivationReview)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(KeyboardActivation.importedSession(file: file, layout: layout) == nil)
    // Project the complete route table into a value-only matcher, never a tap or runner.
    file.requiresActivationReview = false
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let initial = try #require(KeyboardActivation.importedSession(routes: routes))
    let scopes = file.groupScopes
    var checked = 0
    for (id, route) in routes {
      guard route.modeLaunch == nil, route.claimsSharedPrefix != true, route.leaderKey != true,
            route.replacement == nil, route.prefixHoldMilliseconds == nil,
            let rule = scopes[id] else { continue }

      let outside = "org.example.unrelated"
      let allowed: [String]
      let denied: [String]
      switch rule {
      case .all: continue
      case let .allow(ids): allowed = ids; denied = [outside]
      case let .disallow(ids): allowed = [outside]; denied = ids
      }
      func matches(_ bundle: String) -> Bool {
        var session = initial
        for (index, key) in route.keys.enumerated() {
          let decision = session.keyDown(key.signature, isRepeat: false, bundle: bundle)
          if decision.match == .exact(id) {
            #expect(index == route.keys.count - 1)
            return true
          }
        }
        return false
      }
      #expect(!allowed.isEmpty && allowed.allSatisfy(matches))
      #expect(!denied.contains(where: matches))
      checked += 1
    }
    #expect(checked == 201)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `daily window focus commands retain their direction after simulated review`() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let document = try ConfigurationReader.load(from: URL(filePath: path))
    var file = try #require(document.file)
    try #require(file.schemaVersion == ConfigurationFile.nativeVersion && file.requiresActivationReview)
    var inventory = file
    let inventoryRows = isolateManualWorkflows(in: &inventory) { focusInventoryEntry($0) != nil }
    try #require(Set(inventoryRows.map(\.id)).count == inventoryRows.count)
    let entries = inventoryRows.compactMap(focusInventoryEntry)
    try #require(matchesFocusInventory(entries), "Unexpected focus inventory: \(entries.count) entries")

    let rows = isolateManualWorkflows(in: &file) { row in
      row.commands.count == 1 && row.commands[0].isEffectivelyEnabled && row.commands[0].editableWindowFocus != nil
    }
    let first = try #require(rows.first)
    let target = RepeatTestApplication()
    var recorded: [Command.WindowFocus.Kind] = []
    let runner = ServiceRunner(
      frontmostApplication: { target }, hasAccessibility: { true },
      recordAction: { action in
        guard case let .focus(kind) = action else { Issue.record("Unexpected action"); return }

        recorded.append(kind)
      },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.activationReviewRequired) { try await runner.run(first.id) }
    #expect(recorded.isEmpty)
    file.requiresActivationReview = false
    try runner.loadConfiguration(ConfigurationReader.parse(file.encoded()))
    for row in rows {
      #expect(try await runner.run(row.id) == .succeeded)
    }
    #expect(recorded == rows.compactMap { $0.commands.first?.editableWindowFocus?.kind })
  }

  private func isolateManualWorkflows(
    in file: inout ConfigurationFile, matching: (ConfigurationDocument.Workflow) -> Bool,
  ) -> [ConfigurationDocument.Workflow] {
    for index in file.configurations.indices {
      var groups = file.configurations[index].groups.filter {
        $0.isEnabled && !$0.hasApplicationScope && !$0.hasUserModes
      }
      for i in groups.indices {
        groups[i].workflows.removeAll { row in
          !row.isEnabled || row.preventsManualExecution == true ||
            row.commands.contains { $0.legacyPayload != nil } || !matching(row)
        }
      }
      file.configurations[index].groups = groups.filter { !$0.workflows.isEmpty }
    }
    return file.configurations.flatMap(\.groups).flatMap(\.workflows)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `daily manual actions preserve payloads and stop before unapproved effects`() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    var file = try #require(ConfigurationReader.load(from: URL(filePath: path)).file)
    try #require(file.schemaVersion == ConfigurationFile.nativeVersion && file.requiresActivationReview)
    let held = file.keyboardSequenceActivations().filter { $0.sequence.heldLeader == true }.map(\.workflowID)
    let rows = try dailyManualActions(in: &file)
    let target = RepeatTestApplication()
    var recorded: [ServiceRunner.Action] = []
    let runner = ServiceRunner(
      frontmostApplication: { target }, hasAccessibility: { true }, canPost: { true },
      presentNotification: { _, _ in true }, appleScriptConsent: { false }, captureContext: { _, _ in [:] },
      secureInput: { false }, recordAction: { recorded.append($0) },
      openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    file.requiresActivationReview = false
    try runner.loadConfiguration(ConfigurationReader.parse(file.encoded()))
    var totals: [String: Int] = [:]
    for row in rows {
      recorded.removeAll()
      let commands = row.commands.filter(\.isEffectivelyEnabled)
      if let (blocker, reason) = expectedBlocker(commands, runner: runner) {
        await #expect(throws: blocker) { try await runner.run(row.id) }
        #expect(recorded.isEmpty)
        totals[reason, default: 0] += 1
      } else {
        #expect(try await runner.run(row.id) == .succeeded)
        #expect(recorded.count == commands.count)
        #expect(zip(commands, recorded).allSatisfy(matches))
        totals[commands.count > 1 ? "multiple" : recorded.first?.diagnosticName ?? "missing", default: 0] += 1
      }
    }
    print("Daily manual sample:", rows.count, "held overlap:", Set(rows.map(\.id)).intersection(held).count, totals)
    try await verifyKeyboardReceiptCannotRunManually()
  }
}

extension NativeRuntimeAcceptanceTests {
  private func dailyManualActions(in file: inout ConfigurationFile) throws -> [ConfigurationDocument.Workflow] {
    var focusFile = file
    let focus = isolateManualWorkflows(in: &focusFile) { focusInventoryEntry($0) != nil }
    try #require(matchesFocusInventory(focus.compactMap(focusInventoryEntry)), "Unexpected directional inventory")
    let substitutions = focus.filter { $0.commands.first?.editableWindowFocus == nil }
    for row in substitutions {
      let route = try #require(row.importedKeyboardRoute)
      try #require(route.allowedBundles.isEmpty && route.excludedBundleIdentifiers == nil)
      try #require(route.matchesPlainClaim(of: route) && row.commands.first?.pinnedShell?.shellExecution == .executable)
    }

    let rows = isolateManualWorkflows(in: &file) { row in
      row.commands.contains(where: \.isEffectivelyEnabled) && row.commands.allSatisfy {
        switch $0.content {
        case .application, .menuBar, .keyboardSequence, .text, .windowManagement, .windowTiling, .script: true
        default: false
        }
      }
    }
    try #require(Set(rows.map(\.id)).count == rows.count && rows.count == 247 + substitutions.count)
    let entries = rows.map { row in
      let commands = row.commands.map { "\($0.id):\($0.isEffectivelyEnabled ? 1 : 0)" }.joined(separator: ",")
      return "\(row.id)\t\(commands)"
    }
    let expected = substitutions.isEmpty
      ? "b758525b238230781f73a28f2cd7dce6cfe18c2db19239b3698cc9ca2d17a030"
      : "e444aa30d417755e022fae0cd2b78cb09927e6b950caddc69f24da7822a8d136"
    try #require(inventoryFingerprint(entries) == expected, "Unexpected manual action inventory: \(rows.count) rows")
    return rows
  }

  private func verifyKeyboardReceiptCannotRunManually() async throws {
    let fixture = try await ImportedExecutableDispatchTests.Fixture(
      chords: [("l", kVK_ANSI_L)], scenario: .plain, native: true,
    )
    defer { fixture.remove() }
    let receipt = try #require(fixture.approve()["l"])
    try #require(InlineShellApproval.isApproved(receipt, at: fixture.location))
    let runner = fixture.runner()
    defer { runner.stop() }
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("l", cliLocation: fixture.location)
    }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("l", keyboardShell: (fixture.location, receipt))
    }
    #expect(fixture.recorder.effects.isEmpty)
  }

  private func expectedBlocker(
    _ commands: [ConfigurationDocument.CommandRow], runner: ServiceRunner,
  ) -> (ServiceIPC.Failure, String)? {
    guard commands.allSatisfy({ $0.importedApplicationIsAvailable(registrations: runner.modeHost.registrations) })
    else { return (.unsupportedWorkflow, "unavailable destination") }

    for row in commands {
      if case let .script(script) = row.content {
        return script.isSupportedInlineAppleScript
          ? (.appleScriptHostApprovalRequired, "host approval required")
          : (.unsupportedWorkflow, "no script review context")
      }
    }
    return nil
  }

  private func matches(_ row: ConfigurationDocument.CommandRow, _ action: ServiceRunner.Action) -> Bool {
    switch (row.content, action) {
    case let (.application(saved), .savedApplicationOpen(actual, _)): saved == actual
    case let (.application(saved), .application(kind, bundle, modifiers)):
      saved.action == kind && saved.application.bundleIdentifier == bundle && saved.modifiers == modifiers
    case let (.keyboardSequence(saved), .keyboardSequence(actual)): saved == actual
    case let (.menuBar(saved), .menuBar(actual)): saved == actual
    case let (.windowManagement(saved), .management(actual)): saved.kind == actual
    case let (.windowTiling(saved), .tiling(actual)): saved.kind == actual
    case let (.text(saved), .text(actual)):
      switch saved.kind {
      case let .insertText(expected): expected == actual && expected.input.utf8.elementsEqual(actual.input.utf8)
      }
    default: false
    }
  }

  @Test(arguments: [false, true])
  func `native shortcuts dispatch only after review and lose partial matches on disable`(chain: Bool) async throws {
    let state = KeyboardActivationRecoveryTests.Posting()
    let keyboard = state.makeKeyboard(RepeatTestApplication())
    defer { keyboard.stop() }
    let row = ConfigurationDocument.Workflow.nextWindow
    var file = try fixture(row, chain: chain)
    func install() throws {
      state.install(keyboard, document: try ConfigurationReader.parse(file.encoded()))
    }
    try #require(file.requiresActivationReview)
    try install()
    #expect(state.starts == 0)
    file.requiresActivationReview = false
    try install()
    #expect(state.tap == nil)
    file.configurations[0].groups[0].isEnabled = true
    try install()
    if chain {
      try stroke(12, in: state)
      #expect(keyboard.binding?.matcher.pendingChordCount == 1)
      file.configurations[0].groups[0].isEnabled = false
      try install()
      #expect(state.tap == nil)
      file.configurations[0].groups[0].isEnabled = true
      try install()
      #expect(keyboard.binding?.matcher.pendingChordCount == 0)
      try stroke(7, in: state)
    }
    try stroke(12, in: state)
    if chain { try stroke(7, in: state) }
    let deadline = ContinuousClock.now + .seconds(2)
    while state.runs.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(state.runs == [row.id])
    file.requiresActivationReview = true
    try install()
    #expect(state.tap == nil && keyboard.binding == nil)
  }

  private func fixture(_ row: ConfigurationDocument.Workflow, chain: Bool) throws -> ConfigurationFile {
    let group = ConfigurationDocument.Group(
      id: "g", name: "Group", symbol: "", color: "", isEnabled: false, workflows: [row],
    )
    var file = ConfigurationFile(
      configurations: [.init(id: "c", name: "Config", groups: [group])], requiresActivationReview: false,
    )
    file.schemaVersion = ConfigurationFile.nativeVersion
    file.configurations[0].userModes = LegacyJSON("[]")
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: row.id)
    if chain {
      try file.setKeyboardSequence(at: address, sequence: .init(chords: [
        .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 7, modifiers: []),
      ]))
    } else {
      try file.setKeyboardShortcut(at: address, keyCode: 12, modifiers: [.control])
    }
    return file
  }

  private func stroke(_ code: UInt16, in state: KeyboardActivationRecoveryTests.Posting) throws {
    let tap = try #require(state.tap)
    for down in [true, false] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
      event.flags = code == 12 ? [.maskNonCoalesced, .maskControl] : .maskNonCoalesced
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: down ? .keyDown : .keyUp, event: event) != nil)
    }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `pending native snapshot cannot install a binding tap`() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let document = try ConfigurationReader.load(from: URL(filePath: path))
    let file = try #require(document.file)
    try #require(file.schemaVersion == ConfigurationFile.nativeVersion && file.requiresActivationReview)
    try #require(!file.keyboardSequenceActivations().isEmpty)
    let state = KeyboardActivationRecoveryTests.Posting()
    let keyboard = state.makeKeyboard(RepeatTestApplication())
    defer { keyboard.stop() }
    state.install(keyboard, document: document)
    #expect(keyboard.binding == nil && state.starts == 0 && state.runs.isEmpty)
  }
}

private func matchesFocusInventory(_ entries: [String]) -> Bool {
  guard entries.count == 23 else { return false }

  // Pin the two audited inventories without adding private IDs or executable paths to the test.
  let expected = [
    "b3722061a895d98a15e7f4acc8889f799e4980dd0b4110242fe433f9f0a8a376", // 23 native
    "e37f7b5534fb54afef65536e8fa021badbe1ef26b29bedfcf10b51834c415856", // 19 native and four substitutions
  ]
  return expected.contains(inventoryFingerprint(entries))
}

private func inventoryFingerprint(_ entries: [String]) -> String {
  SHA256.hash(data: Data(entries.sorted().joined(separator: "\n").utf8))
    .map { String(format: "%02x", $0) }
    .joined()
}

private func focusInventoryEntry(_ row: ConfigurationDocument.Workflow) -> String? {
  guard row.commands.count == 1, let command = row.commands.first, command.isEffectivelyEnabled else { return nil }

  let address = "\(row.id)\t\(command.id)\t"
  if let focus = command.editableWindowFocus { return address + focus.kind.rawValue }

  guard row.execution == "serial", case let .script(script) = command.content, script.shellExecution == .executable,
        case let .path(path) = script.source,
        ["focus_west.sh", "focus_south.sh", "focus_north.sh", "focus_east.sh"]
          .contains(URL(fileURLWithPath: path).lastPathComponent),
        let keys = row.importedKeyboardRoute?.keys, keys.count == 1, let key = keys.first else { return nil }

  return address + "external\t\(key.code)\t\(key.flags)\t\(path)"
}
#endif
