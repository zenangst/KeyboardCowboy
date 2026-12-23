import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
extension OriginalRebindingTests {
  @Test func `notified edits retire only the changed review across reload and revert`() async throws {
    let meta = #""notification":"bezel","#
    let output = #"{"id":"shared","key":".","modifiers":["^","~","@"]}"#
    let peer = archivedOutput(output, commandMeta: meta).replacingOccurrences(of: "step", with: "peer-step")
    let preceding = #"""
    {"id":"peer","name":"Peer","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"F4","modifiers":["@"]}]}},
    "commands":[\#(peer)]},
    """#
    let draft = try await fixture(
      repeatField: "", output: output, preceding: preceding, rule: nil,
      modifiers: #"["@"]"#, key: "F3", commandMeta: meta,
    )
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    for index in file.configurations[0].groups[0].workflows.indices {
      file.configurations[0].groups[0].workflows[index].preventsManualExecution = true
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let owners = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(owners.keys) == ["w", "peer"])
    let row = try file.workflow(at: address).commands[0]
    let sequence = try #require(row.editableKeyboardSequence)
    let original = try #require(sequence.layoutPlayback)
    try file.setLayoutPlayback(at: address, commandID: row.id, playback: original)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout) == owners)
    var keys = original.keys
    keys[0].label = "x"
    for playback in [.init(keys: keys, iterations: 1), original] {
      try file.setLayoutPlayback(at: address, commandID: row.id, playback: playback)
      file = try #require(ConfigurationReader.parse(file.encoded()).file)
      let workflow = try file.workflow(at: address)
      let saved = try #require(workflow.commands[0].editableKeyboardSequence)
      #expect(saved.meta == sequence.meta && saved.meta.notification == .bezel)
      #expect(saved.layoutPlayback?.keys.first?.shortcutID == "shared")
      #expect(!workflow.executionSupport.isRunnable && !workflow.hasOnlyRepeatableCommands)
      #expect(workflow.importedKeyboardRoute == nil)
      #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["peer"])
      file.requiresActivationReview = false
      #expect(file.approvedImportedKeyboardRoutes(layout: layout) == owners.filter { $0.key == "peer" })
    }
  }

  @Test func `keyboard only notified output retains edges but editing cannot inherit its review`() async throws {
    let output = #"{"id":"nested","key":".","modifiers":["^","~","@"]}"#
    let meta = #""notification":"bezel","#
    let draft = try await fixture(
      repeatField: "", output: output, rule: nil, modifiers: #"["@"]"#, key: "F3", commandMeta: meta,
    )
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "w" })
    let native = file.configurations[0].groups[0].workflows[index].commands[0]
    markFirstWorkflowOpaque(&file, index: index, archive: archivedOutput(output, commandMeta: meta))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let original = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["w"])
    let address = ConfigurationWriter.WorkflowAddress(
      configurationID: file.configurations[0].id, groupID: "g", workflowID: "w",
    )
    try file.editWorkflow(at: address) {
      $0.commands[0] = native
      $0.preventsManualExecution = true
    }
    let reloaded = try ConfigurationReader.parse(file.encoded())
    file = try #require(reloaded.file)
    let guarded = try file.workflow(at: address)
    #expect(!guarded.executionSupport.isRunnable && !guarded.hasOnlyRepeatableCommands)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["w"] == original)
    let key = try #require(original.keys.first)
    let replacement = try #require(original.replacement)
    var input = Input()
    input.rebind.replace(with: routes)
    try verifyNotifiedReplacementEdges(input: &input, key: key, output: replacement)
    try await verifyNotifiedReplacementPlayback(approved: reloaded, key: key, output: replacement)
    try file.setLayoutPlayback(at: address, commandID: native.id, playback: .init(
      keys: [.init(label: "x", modifiers: [.rightCommand], shortcutID: "nested")], iterations: 1,
    ))
    #expect(file.requiresActivationReview)
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
    let edited = try file.workflow(at: address)
    #expect(guarded.commands[0].editableKeyboardSequence?.layoutPlayback?.keys.first?.shortcutID == "nested")
    #expect(edited.commands[0].editableKeyboardSequence?.layoutPlayback?.keys.first?.shortcutID == "nested")
    #expect(edited.commands[0].editableKeyboardSequence?.meta == original.replacementNotification)
    #expect(!edited.executionSupport.isRunnable && !edited.hasOnlyRepeatableCommands)
  }

  @Test(
    arguments: [
      "bezel",
      "capsule",
      "commandPanel",
      "unknown",
      "bare",
      "letter",
      "submit",
      "noRepeat",
      "prefix",
      "extra",
    ],
    [false, true],
  )
  func `notified function key rewrites edges and notifies only on initial press`(
    scenario: String,
    opaque: Bool,
  ) async throws {
    let notification = ["bezel", "commandPanel", "unknown"].contains(scenario) ? scenario : "capsule"
    let prefix = #"""
    {"id":"prefix","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"F3","modifiers":["@"]},\#
    {"key":"x"}]}},"commands":[]},
    """#
    let keyOutput = #"{"key":"\#(scenario == "submit" ? "↩" : ".")","modifiers":["^","~","@"]}"#
    let meta = #""notification":"\#(notification)","#
    let draft = try await fixture(
      repeatField: scenario == "noRepeat" ? #""allowRepeat":false,"# : "",
      output: keyOutput,
      preceding: scenario == "prefix" ? prefix : "",
      rule: nil,
      modifiers: scenario == "bare" ? "[]" : #"["@"]"#,
      key: scenario == "letter" ? "x" : "F3",
      commandMeta: meta,
      sibling: scenario == "extra" ?
        #"{"futureCommand":{"meta":{"id":"extra","enabled":false,"name":"Other"}}}"# : nil,
    )
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(!file.hasImportedKeyboardRoutes)
    let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "w" })
    if opaque { markFirstWorkflowOpaque(&file, index: index, archive: archivedOutput(keyOutput, commandMeta: meta)) }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    guard ["bezel", "capsule", "commandPanel"].contains(scenario) else {
      #expect(file.configurations[0].groups[0].workflows[index].importedKeyboardRoute == nil)
      return
    }

    if opaque { #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["w"]) }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
      .document
    file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let key = try #require(route.keys.first)
    let output = try #require(route.replacement)
    #expect(key.code == kVK_F3 && route.dispatchesRepeat == true && !route.usesPlaybackEdges)
    #expect(route.replacementNotification?.notification?.rawValue == notification)
    var input = Input()
    input.rebind.replace(with: routes)
    try verifyNotifiedReplacementEdges(input: &input, key: key, output: output)
    try await verifyNotifiedReplacementPlayback(approved: approved, key: key, output: output)
    file.configurations[0].groups[0].workflows[index].commands[0].legacyPayload = opaque ? nil : .init("{}")
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  func markFirstWorkflowOpaque(_ file: inout ConfigurationFile, index: Int, archive: String) {
    let row = file.configurations[0].groups[0].workflows[index].commands[0]
    file.configurations[0].groups[0].workflows[index].commands[0] = .init(
      id: row.id,
      name: row.name,
      isEnabled: true,
      kind: "keyboardCommand",
      content: .unsupported,
      legacyPayload: .init(archive),
    )
  }

  func verifyNotifiedReplacementEdges(
    input: inout Input,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    output: ConfigurationFile.ImportedKeyboardRoute.Key,
  ) throws {
    for flags in [CGEventFlags(rawValue: key.flags), CGEventFlags(rawValue: key.flags).subtracting(.maskSecondaryFn)] {
      let down = try #require(try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle))
      #expect(down.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code) && down.flags.rawValue == output
        .flags)
      #expect(try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle, repeatKey: true) == nil)
      let up = try #require(try input.edge(.keyUp, physical: key.code, flags: [], bundle: bundle))
      #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code) && up.flags == down.flags)
    }
    #expect(input.repeats.count == 2 && input.ordinaryDowns == 0 && input.notifications == ["step", "step"])
    #expect(input.repeats.allSatisfy {
      $0.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code) && $0.flags.rawValue == output.flags
    })
  }

  func verifyNotifiedReplacementPlayback(
    approved: ConfigurationDocument,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    output: ConfigurationFile.ImportedKeyboardRoute.Key,
  ) async throws {
    let app = try injectedKeyboardTarget()
    let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var presented: [SavedCommandNotification.Event] = []
    keyboard.presentNotification = { id, event in
      #expect(id == "step")
      presented.append(event)
      return true
    }
    keyboard.replace(
      from: approved,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected queued playback") },
    )
    for type in [CGEventType.keyDown, .keyUp] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: type, event: event) != nil)
      #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code))
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while presented.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(presented == [.success("Replace")])
  }

  @Test(arguments: [false, true])
  func `physical Tab decorates the shared event before replacement lookup`(releaseTabFirst: Bool) async throws {
    let draft = try await fixture()
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    let source = try #require(routes["w"]?.keys.first?.code)
    let destination = try #require(routes["w"]?.replacement?.code)
    let physical = UInt16(kVK_ANSI_E)
    var input = Input()
    input.rebind.replace(with: routes)
    input.modifier.rule = .init()
    input.modifier.rule?.functionTranslations[String(physical)] = source
    #expect(try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: bundle) == nil)
    let down = try input.edge(.keyDown, physical: physical, flags: .maskNonCoalesced, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && down?.flags == targetFlags)
    if releaseTabFirst { _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle) }
    for repeating in [true, false] {
      #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle, repeatKey: repeating) == nil)
    }
    let up = try input.edge(.keyUp, physical: physical, flags: [], bundle: bundle)
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && up?.flags == targetFlags)
    if !releaseTabFirst { _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle) }
    #expect(input.ordinaryDowns == 0 && !input.modifier.awaitsRelease && !input.rebind.isDraining)
    let other = "org.example.Other"
    let letter = UInt16(kVK_ANSI_B)
    #expect(try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: other) == nil)
    for type in [CGEventType.keyDown, .keyUp] {
      let edge = try input.edge(type, physical: letter, flags: .maskNonCoalesced, bundle: other)
      #expect(edge?.getIntegerValueField(.keyboardEventKeycode) == Int64(letter) && edge?.flags == sourceFlags)
    }
    _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: other)
    #expect(input.ordinaryDowns == 1 && !input.modifier.awaitsRelease && !input.rebind.isDraining)
  }

  @Test func `reviewed converted menu owns one app without editing the global replacement`() async throws {
    let scoped = """
    ,{"id":"local","name":"Local","rule":{"allowedBundleIdentifiers":["\(bundle)"]},"workflows":[
      {"id":"menu","name":"Show","execution":"serial","commands":[{"menuBarCommand":{
        "meta":{"enabled":true,"id":"show","name":""},"tokens":[{"menuItem":{"name":"View"}},\
    {"menuItem":{"name":"Show"}}]
      }}],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"<","modifiers":["$","@"]}]}}}
    ]}
    """
    let draft = try await fixture(
      competingGroup: scoped,
      repeatField: "",
      output: #"{"key":"⇥","modifiers":["r$","r@"]}"#,
      rule: nil,
      modifiers: #"["$","@"]"#,
      key: "`",
    )
    let target = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    let sourceID = "com.apple.keylayout.Swedish"
    let source = try KeyCodeSystem.Layout(inputSourceID: sourceID).legacyShortcutLookup()
    var file = try #require(draft.document.file)
    let global = try #require(file.legacyKeyboardRoutes(layout: target, requireMarker: false)["w"])
    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = global
    file.configurations[0].groups[1].workflows[0].importedKeyboardRoute = nil
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "local", workflowID: "menu")
    let preview = try file.previewLayoutConversion(at: address, sourceID: sourceID, source: source, target: target)
    #expect(preview.staged == nil && preview.conversion.globalFallback?.bundle == bundle)
    let staged = try #require(preview.scopedAlternative)
    #expect(staged.approvedImportedKeyboardRoutes(layout: target).isEmpty)
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(staged.encoded()))
    var reviewed = try #require(approved.document.file)
    #expect(reviewed.configurations[0].groups[0].workflows[0].importedKeyboardRoute == global)
    let routes = reviewed.approvedImportedKeyboardRoutes(layout: target)
    let key = try #require(global.keys.first)
    let flags = CGEventFlags(rawValue: key.flags)
    let other = "org.example.Other"
    var input = Input()
    input.rebind.replace(with: routes)
    var session = try #require(KeyboardActivation.importedSession(file: reviewed, layout: target))
    try verifyScopedMenuEvents(&input, session: &session, key: key, flags: flags, other: other)
    try verifyMenuWorkflowToggling(&reviewed, address: address, target: target, global: global)
  }

  func verifyScopedMenuEvents(
    _ input: inout Input,
    session: inout KeyboardTriggers.OriginalKeyboardSession,
    key: ConfigurationFile.ImportedKeyboardRoute.Key,
    flags: CGEventFlags,
    other: String,
  ) throws {
    #expect(session.keyDown(key.signature, isRepeat: false, bundle: other).match == .noMatch)
    let down = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: other)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab))
    _ = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: other, repeatKey: true)
    #expect(input.repeats.count == 1)
    let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: bundle)
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab))
    let local = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle)
    #expect(local?.getIntegerValueField(.keyboardEventKeycode) == Int64(key.code))
    #expect(session.keyDown(key.signature, isRepeat: false, bundle: bundle).match == .exact("menu"))
    #expect(session.keyDown(key.signature, isRepeat: true, bundle: bundle).match != .exact("menu"))
  }

  func verifyMenuWorkflowToggling(
    _ reviewed: inout ConfigurationFile,
    address: ConfigurationWriter.WorkflowAddress,
    target: KeyCodeSystem.Layout.ShortcutLookup,
    global: ConfigurationFile.ImportedKeyboardRoute,
  ) throws {
    try reviewed.editWorkflow(at: address) { $0.isEnabled = false }
    #expect(reviewed.approvedImportedKeyboardRoutes(layout: target) == ["w": global])
    try reviewed.editWorkflow(at: address) { $0.isEnabled = true }
    reviewed.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    #expect(reviewed.approvedImportedKeyboardRoutes(layout: target).isEmpty)
  }

  @Test func `interrupted composed pair releases the actual replacement rather than its intermediate code`(
  ) async throws {
    let draft = try await fixture()
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code)
    let final = try #require(route.replacement)
    var input = Input()
    input.rebind.replace(with: routes)
    input.modifier.rule = .init()
    _ = try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: bundle)
    _ = try input.edge(.keyDown, physical: source, flags: .maskNonCoalesced, bundle: bundle)
    var releases: [UInt16] = []
    try input.modifier.cancel { _, _, _, _ in }
    try input.modifier.releasePairs { code, type, flags, _ in
      releases.append(code)
      #expect(type == .keyUp && flags.rawValue == final.flags)
    }
    input.rebind.lostStream()
    #expect(releases == [final.code])
    #expect(try input.edge(.keyUp, physical: source, flags: [], bundle: bundle) == nil)
    #expect(try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle) == nil)
    #expect(!input.modifier.awaitsRelease && !input.rebind.isDraining)
  }
}
