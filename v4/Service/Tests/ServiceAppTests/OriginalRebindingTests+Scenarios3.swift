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
  @Test(arguments: [
    "standalone",
    "outside",
    "synthetic",
    "modified",
    "otherKeyboard",
    "repeat",
    "different",
    "wildcard",
    "conflict",
    "continuation",
  ])
  func `reviewed identity suppresses only repeats of a forwarded physical press`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = scenario == "outside" ? "org.example.Outside" : try #require(app.bundleIdentifier)
    let draft = try await reviewedIdentityDraft(scenario, bundle: bundle)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    #expect(file.configurations[0].groups[0].workflows.last?.importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if ["repeat", "different", "wildcard", "conflict"].contains(scenario) {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    let route = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["w"])
    let key = try #require(route.keys.first)
    #expect(route.suppressForwardedRepeats == true && route.replacement?.signature == key.signature)
    let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls: [String] = []
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { id, _ in calls.append(id) },
    )
    if scenario == "continuation" {
      try await verifyContinuationDispatch(approved, layout: layout, tap: tap, calls: &calls)
      return
    }
    try verifyForwardedIdentity(scenario, key: key, tap: tap, calls: calls)
    file.configurations[0].groups.removeLast()
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  func reviewedIdentityDraft(_ scenario: String, bundle: String) async throws -> ConfigurationWriter.LegacyImport {
    let leaf = scenario == "wildcard" ? "any" : "g"
    let group = #"""
    ,{"id":"other","name":"Global","workflows":[{"id":"incoming","name":"Incoming",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"\#(leaf)"}]}}}]}
    """#
    let conflict = #"{"id":"conflict","name":"Conflict","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g"}]}}},"#
    let sequence = #"""
    {"id":"open","name":"Open","commands":[{"applicationCommand":{"action":"open",\#
    "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
    "path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"cmd","enabled":true,"name":"Open"}}}],\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"/"},{"key":"g"}]}}},
    """#
    return try await fixture(
      competingGroup: group,
      repeatField: scenario == "repeat" ? "" : #""allowRepeat":false,"#,
      output: scenario == "different" ? #"{"key":"b"}"# : #"{"key":"g"}"#,
      preceding: scenario == "conflict" ? conflict : scenario == "continuation" ? sequence : "",
      rule: scenario == "continuation" ? #"{"allowedBundleIdentifiers":["\#(bundle)"]}"# :
        #"{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]}"#,
      modifiers: "[]",
    )
  }

  func verifyContinuationDispatch(
    _ approved: ConfigurationDocument,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    tap: MachPortSystem.EventTap.Context,
    calls: inout [String],
  ) async throws {
    let incoming = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["open"])
    for stroke in incoming.keys {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true))
      event.flags = .init(rawValue: stroke.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.type = .keyUp
      _ = tap.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(calls == ["open"])
  }

  func verifyForwardedIdentity(
    _ scenario: String,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    tap: MachPortSystem.EventTap.Context,
    calls: [String],
  ) throws {
    func forward(_ type: CGEventType, repeating: Bool = false, device: Int64 = 1) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
      event.flags = scenario == "modified" ? .maskCommand : .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: scenario == "synthetic" ? 99 : 0)
      event.setIntegerValueField(.keyboardEventKeyboardType, value: device)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      let forwarded = tap.deliver(type: type, event: event)
      #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(key.code))
      return forwarded != nil
    }
    #expect(try forward(.keyDown))
    if scenario == "otherKeyboard" { #expect(try forward(.keyDown, repeating: true, device: 2)) }
    #expect(try forward(.keyDown, repeating: true) == !["standalone", "otherKeyboard"].contains(scenario))
    #expect(try forward(.keyUp))
    #expect(try forward(.keyDown, repeating: true))
    #expect(calls.isEmpty)
  }

  @Test(arguments: [#"{"key":"g","modifiers":["fn"]}"#, #"{"key":"any"}"#])
  func `global continuation vetoes an exact scoped fixed output`(continuation: String) async throws {
    let group = #"""
    ,{"id":"other","name":"Global","workflows":[{"id":"sequence","name":"Sequence",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a"},\#(continuation)]}}}]}
    """#
    let draft = try await fixture(competingGroup: group, output: #"{"key":"⇞"}"#)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test(arguments: [true, false])
  func `a scoped rewrite leaves the second stroke of a global chord untouched`(fixed: Bool) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let sequence = #"""
    {"id":"sequence","name":"Sequence","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"⇥","modifiers":["^"]},\#
    {"key":"g","modifiers":["^"]}]}}}
    """#
    let duplicate = sequence.replacingOccurrences(of: "sequence", with: "duplicate")
    let group = #",{"id":"other","name":"Global","workflows":[\#(sequence),\#(duplicate)]}"#
    let draft = try await fixture(
      competingGroup: group,
      repeatField: fixed ? "" : #""allowRepeat":false,"#,
      output: fixed ? #"{"key":"⇞"}"# : #"{"key":"d","modifiers":["@"]}"#,
      rule: #"{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]}"#,
      modifiers: #"["^"]"#,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    file = try #require(approved.file)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["w"])
    #expect((route.dispatchesRepeat == true) == fixed)
    verifyScopedRouteRemoval(&file, layout: layout, route: route)
    try verifyGuardedPair(approved, app: app, route: route)
  }

  @Test(arguments: ["true", "false", "1"])
  func `only exact scoped pass through protects the terminal without activating its prefix`(
    pass: String,
  ) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let output = archivedOutput(#"{"key":"a"}"#, commandMeta: "")
    let preceding = #"""
    {"id":"prefix","name":"Prefix","commands":[\#(output)],"trigger":{"keyboardShortcuts":{
    "passthrough":\#(pass),"allowRepeat":false,"shortcuts":[{"key":"b","modifiers":["^"]},
    {"key":"g","modifiers":["^"]}]}}},
    """#
    let draft = try await fixture(
      preceding: preceding, rule: #"{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]}"#,
      modifiers: #"["^"]"#,
    )
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    let proposals = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    if pass != "true" {
      #expect(proposals["w"] == nil)
      return
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    file = try #require(approved.file)
    let owners = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(owners["w"])
    #expect(owners.count == 1)
    #expect(!route.matchesScope("org.example.Outside"))
    try verifyGuardedPair(approved, app: app, route: route)
    file.configurations[0].groups[0].workflows.removeFirst()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  private func verifyGuardedPair(
    _ approved: ConfigurationDocument, app: NSRunningApplication, route: ConfigurationFile.ImportedKeyboardRoute,
  ) throws {
    let path = try #require(route.guardedIncomingPaths?.first)
    try #require(path.count == 2)
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disrupted,
        operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }),
      )
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected workflow dispatch") },
    )
    let context = try #require(tap)
    try assertForwardedPair(path[0], code: path[0].code, through: context)
    try assertForwardedPair(path[1], code: path[1].code, through: context)
    try assertForwardedPair(path[1], code: #require(route.replacement?.code), through: context)
  }

  func verifyScopedRouteRemoval(
    _ file: inout ConfigurationFile,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    route: ConfigurationFile.ImportedKeyboardRoute,
  ) {
    file.configurations[0].groups[1].workflows.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == route)
    file.configurations[0].groups.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  func assertForwardedPair(
    _ key: ConfigurationFile.ImportedKeyboardRoute.Key,
    code: UInt16,
    through context: MachPortSystem.EventTap.Context,
  ) throws {
    for down in [true, false] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let forwarded = try #require(context.deliver(type: event.type, event: event))
      #expect(forwarded.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
    }
  }

  @Test(arguments: [false, true])
  func `timed exact replacement drains its press after disable or deletion`(delete: Bool) async throws {
    let draft = try await fixture(repeatField: #""allowRepeat":false,"holdDuration":1,"#)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code)
    let target = try #require(route.replacement)
    var input = Input()
    input.rebind.replace(with: routes)
    let down = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code))
    #expect(try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: bundle, repeatKey: true) == nil)
    #expect(input.repeats.isEmpty)

    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    if delete { try file.removeWorkflow(at: address) } else { try file.setWorkflowEnabled(false, at: address) }
    let remaining = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(remaining.isEmpty)
    input.rebind.replace(with: remaining)
    let up = try input.edge(.keyUp, physical: source, flags: [], bundle: bundle)
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code) && up?.flags == targetFlags)
    let next = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: bundle)
    #expect(next?.getIntegerValueField(.keyboardEventKeycode) == Int64(source) && next?.flags == sourceFlags)
  }

  @Test func `timed replacement cannot claim an overlapping root or continuation`() async throws {
    for keys in [#"{"key":"g","modifiers":["fn"]},{"key":"x"}"#, #"{"key":"x"},{"key":"g","modifiers":["fn"]}"#] {
      let competitor = #"""
      {"id":"branch","name":"Branch","trigger":{"keyboardShortcuts":{"shortcuts":[\#(keys)]}},"commands":[]},
      """#
      let draft = try await fixture(repeatField: #""holdDuration":0.08,"#, preceding: competitor)
      #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
    }
  }
}
