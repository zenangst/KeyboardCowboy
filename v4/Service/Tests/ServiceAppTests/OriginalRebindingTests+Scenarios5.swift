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
  @Test(arguments: ["plain", "global", "timed"])
  func `a reviewed repeating key ignores disabled siblings until reenabled`(incoming: String) async throws {
    let timed = incoming == "timed"
    let rule = timed ? #""rule":{"allowedBundleIdentifiers":["org.example.Source"]},"# : ""
    let delay = timed ? #""holdDuration":0.05,"# : ""
    let group = #"""
    ,{"id":"other","name":"Other",\#(rule)"workflows":[{"id":"seq","name":"Sequence",\#
    "trigger":{"keyboardShortcuts":{\#(delay)"shortcuts":[{"key":"b","modifiers":["^"]},{"key":"g",\#
    "modifiers":["^"]}]}}}]}
    """#
    let unused = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"x"}]}}},\#
    "meta":{"id":"unused","enabled":false,"name":"Disabled"}}}
    """#
    let draft = try await fixture(
      competingGroup: incoming == "plain" ? "" : group,
      repeatField: timed ? #""allowRepeat":true,"# : "",
      output: timed ? #"{"key":"d","modifiers":["@"]}"# : #"{"key":"⇟"}"#,
      modifiers: #"["^"]"#,
      sibling: unused,
      siblingFirst: !timed,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    let commands = file.configurations[0].groups[0].workflows[0].commands
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    file = try #require(await ConfigurationWriter.prepareActivationApproval(in: pending).document.file)
    let saved = file.configurations[0].groups[0].workflows[0].commands
    #expect(saved.map { $0.legacyPayload?.source } == commands.map { $0.legacyPayload?.source })
    #expect(saved.filter(\.isEffectivelyEnabled).map(\.id) == ["step"])
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    #expect(route.dispatchesRepeat == true && route.keyTap == nil)
    #expect((route.guardedIncomingPaths != nil) == (incoming == "global"))
    let key = try #require(route.keys.first)
    let output = try #require(route.replacement)
    #expect(Int(output.code) == (timed ? kVK_ANSI_D : kVK_PageDown))
    var input = Input()
    input.rebind.replace(with: routes)
    try verifyEnabledSiblingEdges(input: &input, route: route, key: key, output: output, timed: timed)
    try await verifyEnablingSiblingInvalidates(&file, layout: layout)
  }

  func verifyEnabledSiblingEdges(
    input: inout Input,
    route: ConfigurationFile.ImportedKeyboardRoute,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    output: ConfigurationFile.ImportedKeyboardRoute.Key,
    timed: Bool,
  ) throws {
    let flags = CGEventFlags(rawValue: key.flags)
    if timed {
      let prefix = try #require(route.guardedPrecedingKeys?.first)
      _ = try input.edge(.keyDown, physical: prefix.code, flags: flags, bundle: bundle)
      let leaf = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle)
      #expect(leaf?.getIntegerValueField(.keyboardEventKeycode) == Int64(key.code))
      _ = try input.edge(.keyUp, physical: key.code, flags: [], bundle: bundle)
      _ = try input.edge(.keyUp, physical: prefix.code, flags: [], bundle: bundle)
    }
    let down = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code))
    _ = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle, repeatKey: true)
    #expect(input.repeats.count == 1)
    let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: bundle)
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code))
  }

  func verifyEnablingSiblingInvalidates(
    _ file: inout ConfigurationFile,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) async throws {
    try file.setCommandEnabled(
      true,
      commandID: "unused",
      at: .init(configurationID: "c", groupID: "g", workflowID: "w"),
    )
    let edited = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let reapproved = try #require(await ConfigurationWriter.prepareActivationApproval(in: edited).document.file)
    #expect(reapproved.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  @Test func `transformed physical events are rewritten once and drain across focus and reload`() async throws {
    let draft = try await fixture()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try #require(draft.document.file)
    #expect(pending.approvedImportedKeyboardRoutes(layout: layout).isEmpty && draft.requiresSeparateActivationReview)
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code), destination = try #require(route.replacement?.code)
    var input = Input()
    input.rebind.replace(with: routes)
    let physical = UInt16(kVK_ANSI_B)
    func decorate(_ event: CGEvent) {
      event.setIntegerValueField(.keyboardEventKeycode, value: Int64(source))
      event.flags = sourceFlags
    }
    let down = try input.edge(
      .keyDown,
      physical: physical,
      flags: .maskNonCoalesced,
      bundle: bundle,
      transform: decorate,
    )
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && down?.flags == targetFlags)
    #expect(input.ordinaryDowns == 0)
    input.rebind.replace(with: [:])
    #expect(try input
      .edge(.keyDown, physical: physical, flags: [], bundle: "org.example.Other", repeatKey: true) == nil)
    let orphan = try input.edge(.keyUp, physical: source, flags: [], bundle: bundle)
    #expect(orphan?.getIntegerValueField(.keyboardEventKeycode) == Int64(source))
    let up = try input.edge(.keyUp, physical: physical, flags: [], bundle: "org.example.Other")
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && up?.flags == targetFlags)
    #expect(!input.rebind.isDraining && KeyboardActivation.importedSession(file: file, layout: layout) == nil)
    input.rebind.replace(with: routes)
    try verifyUnmatchedTransformedEdges(input: &input, source: source, bundle: bundle)
    try verifyDrainAfterLostStream(input: &input, source: source, bundle: bundle)
  }

  func verifyUnmatchedTransformedEdges(input: inout Input, source: UInt16, bundle: String) throws {
    for (scope, secure, eligible, pid) in [
      (bundle, true, true, 0),
      (bundle, false, false, 0),
      (bundle, false, true, 99),
      ("org.example.Other", false, true, 0),
    ] {
      let miss = try input.edge(
        .keyDown,
        physical: source,
        flags: sourceFlags,
        bundle: scope,
        secure: secure,
        mayBegin: eligible,
        pid: Int64(pid),
      )
      #expect(miss?.getIntegerValueField(.keyboardEventKeycode) == Int64(source) && !input.rebind.isDraining)
      #expect(try input.edge(.keyDown, physical: source, flags: [], bundle: scope, repeatKey: true) != nil)
    }
  }

  func verifyDrainAfterLostStream(input: inout Input, source: UInt16, bundle: String) throws {
    for secure in [false, true] {
      _ = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: bundle)
      if !secure { input.rebind.lostStream() }
      let up = try input.edge(.keyUp, physical: source, flags: [], bundle: bundle, secure: secure)
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(source) && !input.rebind.isDraining)
    }
    _ = try input.edge(.keyDown, physical: source, flags: .maskNonCoalesced, bundle: bundle)
    #expect(!input.rebind.isDraining)
  }

  @Test(arguments: [
    #""rule":{"allowedBundleIdentifiers":["org.example.Source","org.example.Other"]}"#,
    #""rule":{"disallowedBundleIdentifiers":["org.example.Source"]}"#,
    #""rule":{"allowedBundleIdentifiers":["org.example.Source"],"disallowedBundleIdentifiers":["org.example.Other"]}"#,
    #""userModes":[{"id":"m","name":"Mode","isEnabled":false}]"#,
  ])
  func `an overlapping unsupported claim blocks rather than changing scope`(constraint: String) async throws {
    let group = #"""
    ,{"id":"g2","name":"Other",\#(constraint),"workflows":[{"id":"other","name":"Partial",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"G","modifiers":["fn"]},{"key":"a"}]}}}]}
    """#
    let draft = try await fixture(competingGroup: group)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test(arguments: [
    #"{"key":"G","modifiers":["fn"]},{"key":"a"}"#,
    #"{"key":"a"},{"key":"G","modifiers":["fn"]}"#,
  ])
  func `a sequence in one named app blocks the multi-app replacement everywhere`(shortcuts: String) async throws {
    let group = #"""
    ,{"id":"g2","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[{"id":"seq",\#
    "name":"Sequence","trigger":{"keyboardShortcuts":{"shortcuts":[\#(shortcuts)]}}}]}
    """#
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    for competitor in ["", group] {
      let draft = try await fixture(
        competingGroup: competitor,
        rule: #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Other"]}"#,
      )
      let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
      let route = file.approvedImportedKeyboardRoutes(layout: layout)["w"]
      #expect(route?.allowedBundles == (competitor.isEmpty ? ["org.example.Other", "org.example.Source"] : nil))
    }
  }

  @Test func `layout resolved app replacement outranks global and earlier app entries`() async throws {
    let global = #"""
    ,{"id":"global","name":"Global","workflows":[{"id":"other","name":"Other",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}}}]}
    """#
    let earlier = #"""
    {"id":"earlier","name":"Earlier","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}}},
    """#
    let draft = try await fixture(competingGroup: global, preceding: earlier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code), target = try #require(route.replacement?.code)
    var input = Input()
    input.rebind.replace(with: routes)
    let down = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(target))
    let up = try input.edge(.keyUp, physical: source, flags: [], bundle: "other")
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(target))
    let miss = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: "other")
    #expect(miss?.getIntegerValueField(.keyboardEventKeycode) == Int64(source))
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }
}
