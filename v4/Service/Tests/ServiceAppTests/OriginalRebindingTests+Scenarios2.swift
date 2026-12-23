import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
extension OriginalRebindingTests {
  @Test(arguments: ["", #""allowRepeat":true,"#, #""holdDuration":0.08,"#])
  func `only owned physical repeats dispatch and the final up survives cancellation`(repeatField: String) async throws {
    let draft = try await fixture(repeatField: repeatField)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = approved.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let physical = UInt16(kVK_ANSI_E), logical = try #require(route.keys.first?.code)
    let target = try #require(route.replacement)
    var input = Input()
    input.modifier.rule = .init()
    input.modifier.rule?.functionTranslations[String(physical)] = logical
    for interruption in ["focus", "reload", "duplicate", "modifier"] {
      input.rebind.replace(with: routes)
      input.repeats.removeAll()
      _ = try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: bundle)
      let down = try input.edge(.keyDown, physical: physical, flags: .maskNonCoalesced, bundle: bundle)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code))
      for _ in 0 ..< 3 {
        #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle, repeatKey: true) == nil)
      }
      switch interruption {
      case "reload": input.rebind.replace(with: [:])
      case "duplicate": _ = try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle)
      case "modifier": _ = try input.edge(.flagsChanged, physical: UInt16(kVK_Shift), flags: .maskShift, bundle: bundle)
      default: _ = try input.edge(.keyDown, physical: physical, flags: [], bundle: "other", repeatKey: true)
      }
      #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle, repeatKey: true) == nil)
      let up = try input.edge(.keyUp, physical: physical, flags: [], bundle: "other")
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code) && up?.flags == targetFlags)
      _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle)
      #expect(input.repeats.count == 3 && input.ordinaryDowns == 0 && !input.rebind.isDraining)
    }
  }

  @Test func `a scoped prefix reserves its app even when the prefix cannot migrate`() async throws {
    let prefix = #"""
    ,{"id":"g2","name":"Shared leader","rule":{"allowedBundleIdentifiers":["org.example.Excluded",\#
    "org.example.Leader"]},"workflows":[{"id":"leader","name":"Hold",\#
    "trigger":{"keyboardShortcuts":{"holdDuration":0.08,"shortcuts":[{"key":"g","modifiers":["fn"]},{"key":"x"}]}}}]}
    """#
    let draft = try await fixture(
      competingGroup: prefix,
      rule: #"{"disallowedBundleIdentifiers":["org.example.Excluded"]}"#,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let w = try #require(routes["w"])
    #expect(w.excludedBundleIdentifiers == ["org.example.Excluded", "org.example.Leader"] && routes.count == 1)
    let code = try #require(w.keys.first?.code), target = try #require(w.replacement?.code)
    var input = Input()
    input.rebind.replace(with: routes)
    for app in [nil, "org.example.Excluded", "org.example.Leader", "unlisted"] {
      let eligible = app == "unlisted"
      let down = try input.edge(.keyDown, physical: code, flags: sourceFlags, bundle: app)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(eligible ? target : code))
      #expect(input.rebind.isDraining == eligible)
      _ = try input.edge(.keyUp, physical: code, flags: [], bundle: app)
    }
    let pending = try input.edge(.keyDown, physical: code, flags: sourceFlags, bundle: "unlisted", mayBegin: false)
    #expect(pending?.getIntegerValueField(.keyboardEventKeycode) == Int64(code) && !input.rebind.isDraining)
    file.configurations[0].groups.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test func `fixed page output follows the last exact scoped row and releases in the original pair`() async throws {
    let preceding = #"""
    {"id":"older","name":"Older","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}}},
    """#
    let draft = try await fixture(
      output: #"{"key":"⇞"}"#,
      preceding: preceding,
      rule: #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Second"]}"#,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try #require(draft.document.file)
    #expect(pending.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code)
    #expect(routes.count == 1 && route.allowedBundles == ["org.example.Second", bundle])
    var input = Input()
    input.rebind.replace(with: routes)
    for app in [bundle, "org.example.Second", "org.example.Unlisted"] {
      let code = app == "org.example.Unlisted" ? source : UInt16(kVK_PageUp)
      let down = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: app)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
      let up = try input.edge(.keyUp, physical: source, flags: [], bundle: "elsewhere")
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
    }
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test(arguments: ["identity", "menu", "system"], ["valid", "unknown", "queued", "repeat", "release"])
  func `inactive ownership pins a generation through dispatch and forwarded edges`(
    _ kind: String,
    _ invalidation: String,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let setup = try await prepareInactiveOwnership(kind, bundle: bundle)
    let layout = setup.layout
    let id = setup.id
    let file = setup.file
    let key = setup.key
    let trigger = setup.trigger
    let blocked = setup.blocked
    if invalidation == "valid" {
      verifyInvalidatedInactiveFallbacks(file, layout: layout, approved: blocked, trigger: trigger)
    }
    let document = try ConfigurationReader.parse(file.encoded())
    let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls = [UUID]()
    let mode = LegacyUserModeState.Key(configurationID: "c", modeID: "layer")
    var state = LegacyUserModeState()
    if invalidation != "unknown" { state.update(approvedModes: [mode]) }
    let token = state.generation(mode, enabled: false)
    keyboard.replace(
      from: document,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unconditional dispatch") },
      modeActivation: { state.generation($0, enabled: $1) },
      runInactive: { selected, target, generation in
        #expect(selected == id && target == app)
        calls.append(generation)
      },
    )
    let consumes = kind == "system" && token != nil
    #expect(try forwards(.keyDown, key: key, tap: tap) == !consumes)
    if invalidation == "queued" { invalidate(&state, mode: mode) }
    let dispatched = kind != "identity" && token != nil && invalidation != "queued"
    await waitForInactiveDispatch(dispatched) { !calls.isEmpty }
    if invalidation == "repeat" { invalidate(&state, mode: mode) }
    let stale = ["unknown", "queued", "repeat"].contains(invalidation)
    #expect(try forwards(.keyDown, key: key, tap: tap, repeating: true) == (!consumes && stale))
    #expect(try forwards(.keyDown, key: key, tap: tap, repeating: true) == (!consumes && stale))
    if invalidation == "release" { invalidate(&state, mode: mode) }
    #expect(try forwards(.keyUp, key: key, tap: tap) == !consumes)
    #expect(try forwards(.keyDown, key: key, tap: tap, repeating: true))
    await Task.yield()
    #expect(try calls == (dispatched ? [#require(token)] : []))
    #expect(state.enabledModes.isEmpty)
    if kind == "system", invalidation == "valid" {
      try await verifyInactiveSystemRunner(app: app, document: document, id: id, mode: mode)
    }
  }

  struct InactiveOwnershipSetup {
    let file: ConfigurationFile
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let id: String
    let key: ConfigurationFile.ImportedKeyboardRoute.Key
    let trigger: LegacyJSON
    let blocked: [String: ConfigurationFile.ImportedKeyboardRoute]
  }

  func prepareInactiveOwnership(
    _ kind: String,
    bundle: String,
  ) async throws -> InactiveOwnershipSetup {
    let draft = try await inactiveOwnershipDraft(bundle: bundle)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    var file = try #require(draft.document.file)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let id = kind == "identity" ? "w" : kind
    let original = try #require(file.approvedImportedKeyboardRoutes(layout: layout)[id])
    let key = original.keys[0]
    let definition = LegacyJSON(#"[{"id":"layer","name":"Layer","isEnabled":false}]"#)
    file.configurations[0].userModes = definition
    let trigger = try #require(file.configurations[0].groups[0].workflows.first { $0.id == id }?.trigger)
    let claim = ConfigurationDocument.Workflow(
      id: "reserved",
      name: "Reserved",
      isEnabled: true,
      commands: [],
      trigger: trigger,
    )
    file.configurations[0].groups.append(.init(
      id: "layer-group",
      name: "Layer",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [claim],
      userModes: definition,
    ))
    let blocked = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(blocked[id] == nil)
    #expect(file.inactiveModeFallbacks(layout: layout, approved: blocked)[id]?.route == original)
    return .init(
      file: file,
      layout: layout,
      id: id,
      key: key,
      trigger: trigger,
      blocked: blocked,
    )
  }

  @Test(arguments: ["identity", "menu", "system"])
  func `native mode claims only restore unambiguous single-key fallbacks`(_ kind: String) async throws {
    let setup = try await prepareInactiveOwnership(kind, bundle: "example.app")
    var file = try setup.file.withholdingIncompleteWorkflows(layout: setup.layout)
    file.requiresActivationReview = false
    let approved = file.approvedImportedKeyboardRoutes(layout: setup.layout)
    #expect(approved == setup.blocked)
    let fallback = file.inactiveModeFallbacks(layout: setup.layout, approved: approved)
    #expect(fallback[setup.id]?.mode == "layer")
    #expect(fallback[setup.id]?.route.keys.first == setup.key)
    let binding = try #require(file.configurations[0].groups[2].workflows[0].keyboardBinding)
    for option in ["leader", "hold", "keep", "sequence"] {
      var invalid = binding
      switch option {
      case "leader": invalid.leaderKey = false
      case "hold": invalid.holdDuration = 0
      case "keep": invalid.keepLastPartialMatch = false
      default: invalid.shortcuts.append(.init(key: "a"))
      }
      file.configurations[0].groups[2].workflows[0].keyboardBinding = invalid
      #expect(file.inactiveModeFallbacks(layout: setup.layout, approved: approved).isEmpty)
    }
  }

  func waitForInactiveDispatch(_ shouldWait: Bool, hasCalls: () -> Bool) async {
    if shouldWait {
      let deadline = ContinuousClock.now + .seconds(1)
      while !hasCalls(), ContinuousClock.now < deadline { await Task.yield() }
    } else {
      await Task.yield()
    }
  }

  func inactiveOwnershipDraft(bundle: String) async throws -> ConfigurationWriter.LegacyImport {
    let incoming = #"""
    ,{"id":"incoming","name":"Other","workflows":[{"id":"path","name":"Sequence",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"g"}]}}}]}
    """#
    let menu = #"""
    {"id":"menu","name":"Choose","trigger":{"keyboardShortcuts":{"allowRepeat":false,"passthrough":true,\#
    "shortcuts":[{"key":"⎋"}]}},"commands":[{"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},\#
    "tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Choose"}}]}}]},
    """#
    let system = #"""
    {"id":"system","name":"System","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"s","modifiers":["~",\#
    "@"]}]}},"commands":[{"systemCommand":{"kind":"missionControl","meta":{"id":"s","name":"System",\#
    "enabled":true}}}]},
    """#
    return try await fixture(
      competingGroup: incoming,
      output: #"{"key":"g"}"#,
      preceding: menu + system,
      rule: #"{"allowedBundleIdentifiers":["\#(bundle)"]}"#,
      modifiers: "[]",
    )
  }

  func verifyInvalidatedInactiveFallbacks(
    _ file: ConfigurationFile,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    approved: [String: ConfigurationFile.ImportedKeyboardRoute],
    trigger: LegacyJSON,
  ) {
    var unknown = file
    unknown.configurations[0].userModes = nil
    #expect(unknown.inactiveModeFallbacks(layout: layout, approved: approved).isEmpty)
    var ambiguous = file
    ambiguous.configurations[0].groups[2].workflows.append(.init(
      id: "duplicate",
      name: "Other",
      isEnabled: true,
      commands: [],
      trigger: trigger,
    ))
    #expect(ambiguous.inactiveModeFallbacks(layout: layout, approved: approved).isEmpty)
    var pending = file
    pending.requiresActivationReview = true
    #expect(pending.inactiveModeFallbacks(layout: layout, approved: approved).isEmpty)
  }

  func invalidate(_ state: inout LegacyUserModeState, mode: LegacyUserModeState.Key) {
    state.update(approvedModes: nil)
    state.update(approvedModes: [mode])
  }

  func forwards(
    _ type: CGEventType,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    tap: MachPortSystem.EventTap.Context,
    repeating: Bool = false,
  ) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
    return tap.deliver(type: type, event: event) != nil
  }

  func verifyInactiveSystemRunner(
    app: NSRunningApplication,
    document: ConfigurationDocument,
    id: String,
    mode: LegacyUserModeState.Key,
  ) async throws {
    var effects = 0
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      runSavedSystemAction: { _, _ in effects += 1; return .invoked },
      secureInput: { false },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let saved = try #require(runner.legacyUserModes.generation(mode, enabled: false))
    let pid = app.processIdentifier
    #expect(try await runner.run(
      id,
      origin: .keyboardTrigger(processIdentifier: pid),
      matchedApplication: app,
      inactiveGeneration: saved,
    ) == .succeeded)
    runner.configurationReloadFailed = true
    runner.configurationReloadFailed = false
    #expect(try await runner.run(
      id,
      origin: .keyboardTrigger(processIdentifier: pid),
      matchedApplication: app,
      inactiveGeneration: saved,
    ) == .noOp)
    #expect(effects == 1 && runner.legacyUserModes.enabledModes.isEmpty)
  }
}
