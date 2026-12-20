import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
struct OriginalRebindingTests {
  private let bundle = "org.example.Source"
  private let sourceFlags = CGEventFlags([.maskNonCoalesced, .maskSecondaryFn])
  private let targetFlags = CGEventFlags(rawValue: 0x0010_0108)

  /// The same event instance crosses both stages. A forwarded replacement must never reach the ordinary workflow queue.
  @MainActor
  private struct Input {
    var rebind = KeyboardActivation.OriginalRebinding()
    let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
    var ordinaryDowns = 0
    var repeats: [CGEvent] = []
    var notifications: [String] = []
    var modifier = SystemFunctionInput()

    mutating func edge(
      _ type: CGEventType,
      physical: UInt16,
      flags: CGEventFlags,
      bundle: String?,
      repeatKey: Bool = false,
      secure: Bool = false,
      mayBegin: Bool = true,
      pid: Int64 = 0,
      transform: (CGEvent) -> Void = { _ in }
    ) throws -> CGEvent? {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: physical, keyDown: type == .keyDown))
      event.flags = flags
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
      let result = router.route(event, type: type) { input in
        KeyboardActivation.route(input, remap: { raw in
          transform(raw.event)
          guard modifier.rule != nil else { return true }

          do { return try modifier.route(raw, eligible: true, emit: { _, _, _, _ in }) ?? true }
          catch { Issue.record(error); return false }
        }, afterRemap: { input in
          switch rebind.receive(input, bundle: bundle, secure: secure, mayBegin: mayBegin) {
          case let .dispatchRepeat(down):
            #expect(down !== event && down.type == .keyDown && down.getIntegerValueField(.keyboardEventAutorepeat) == 1)
            #expect(down.getIntegerValueField(.eventSourceUserData) == KeyboardActivation.syntheticSignature)
            repeats.append(down)
            return false
          case let .forward(notification):
            if let notification { notifications.append(notification.id) }
            if modifier.rule != nil, input.type == .keyDown {
              do { return try modifier.finishMatch(input, forwards: true, emit: { _, _, _, _ in }) }
              catch { Issue.record(error); return false }
            }
            return true
          case .suppress: return false
          case .unhandled: return nil
          }
        }, match: { _ in ordinaryDowns += 1 }) ? .passThrough : .suppress
      }
      #expect(result == nil || result === event)
      return result
    }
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
      "extra"
    ],
    [false, true]
  )
  func `notified function key rewrites edges and notifies only on initial press`(
    scenario: String,
    opaque: Bool
  ) async throws {
    let notification = ["bezel", "commandPanel", "unknown"].contains(scenario) ? scenario : "capsule"
    let prefix = #"""
    {"id":"prefix","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"F3","modifiers":["@"]},\#
    {"key":"x"}]}},"commands":[]},
    """#
    let draft = try await fixture(
      repeatField: scenario == "noRepeat" ? #""allowRepeat":false,"# : "",
      output: #"{"key":"\#(scenario == "submit" ? "↩" : ".")","modifiers":["^","~","@"]}"#,
      preceding: scenario == "prefix" ? prefix : "",
      rule: nil,
      modifiers: scenario == "bare" ? "[]" : #"["@"]"#,
      key: scenario == "letter" ? "x" : "F3",
      commandMeta: #""notification":"\#(notification)","#,
      sibling: scenario == "extra" ?
        #"{"futureCommand":{"meta":{"id":"extra","enabled":false,"name":"Other"}}}"# : nil
    )
    var file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(!file.hasImportedKeyboardRoutes)
    let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "w" })
    if opaque {
      let row = file.configurations[0].groups[0].workflows[index].commands[0]
      file.configurations[0].groups[0].workflows[index].commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: true,
        kind: row.kind,
        content: .unsupported,
        legacyPayload: row.legacyPayload
      )
    }
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    guard ["bezel", "capsule", "commandPanel"].contains(scenario) else {
      #expect(file.configurations[0].groups[0].workflows[index].importedKeyboardRoute == nil)
      return
    }

    if opaque { #expect(file.activationReview().keyboardOnlyWorkflows.map(\.id) == ["w"]) }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let key = try #require(route.keys.first)
    let output = try #require(route.replacement)
    #expect(key.code == kVK_F3 && route.dispatchesRepeat == true && !route.usesPlaybackEdges)
    #expect(route.replacementNotification?.notification?.rawValue == notification)
    var input = Input()
    input.rebind.replace(with: routes)
    for flags in [CGEventFlags(rawValue: key.flags), CGEventFlags(rawValue: key.flags).subtracting(.maskSecondaryFn)] {
      let down = try #require(try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle))
      #expect(down.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code) && down.flags.rawValue == output
        .flags)
      #expect(try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle, repeatKey: true) == nil)
      let up = try #require(try input.edge(.keyUp, physical: key.code, flags: [], bundle: bundle))
      #expect(up.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code) && up.flags == down.flags)
    }
    #expect(input.repeats.count == 2 && input.ordinaryDowns == 0 && input.notifications == ["step", "step"])
    #expect(input.repeats
      .allSatisfy {
        $0.getIntegerValueField(.keyboardEventKeycode) == Int64(output.code) && $0.flags.rawValue == output.flags })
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
      run: { _, _ in Issue.record("Unexpected queued playback") }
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
    file.configurations[0].groups[0].workflows[index].commands[0].legacyPayload = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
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
      key: "`"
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
      rule: #"{"disallowedBundleIdentifiers":["org.example.Excluded"]}"#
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
      rule: #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Second"]}"#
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
    _ invalidation: String
  ) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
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
    let draft = try await fixture(
      competingGroup: incoming,
      output: #"{"key":"g"}"#,
      preceding: menu + system,
      rule: #"{"allowedBundleIdentifiers":["\#(bundle)"]}"#,
      modifiers: "[]"
    )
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
      trigger: trigger
    )
    file.configurations[0].groups.append(.init(
      id: "layer-group",
      name: "Layer",
      symbol: "",
      color: "",
      isEnabled: true,
      workflows: [claim],
      userModes: definition
    ))
    let blocked = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(blocked[id] == nil)
    #expect(file.inactiveModeFallbacks(layout: layout, approved: blocked)[id]?.route == original)
    if invalidation == "valid" {
      var unknown = file
      unknown.configurations[0].userModes = nil
      #expect(unknown.inactiveModeFallbacks(layout: layout, approved: blocked).isEmpty)
      var ambiguous = file
      ambiguous.configurations[0].groups[2].workflows.append(.init(
        id: "duplicate",
        name: "Other",
        isEnabled: true,
        commands: [],
        trigger: trigger
      ))
      #expect(ambiguous.inactiveModeFallbacks(layout: layout, approved: blocked).isEmpty)
      var pending = file
      pending.requiresActivationReview = true
      #expect(pending.inactiveModeFallbacks(layout: layout, approved: blocked).isEmpty)
    }
    let document = try ConfigurationReader.parse(file.encoded())
    let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var calls = [UUID]()
    let mode = LegacyUserModeState.Key(configurationID: "c", modeID: "layer")
    var state = LegacyUserModeState()
    if invalidation != "unknown" { state.update(approvedModes: [mode]) }
    let token = state.generation(mode, enabled: false)
    func invalidate() {
      state.update(approvedModes: nil)
      state.update(approvedModes: [mode])
    }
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
      }
    )
    func forwards(_ type: CGEventType, repeating: Bool = false) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      return tap.deliver(type: type, event: event) != nil
    }
    let consumes = kind == "system" && token != nil
    #expect(try forwards(.keyDown) == !consumes)
    if invalidation == "queued" { invalidate() }
    let dispatched = kind != "identity" && token != nil && invalidation != "queued"
    if dispatched {
      let deadline = ContinuousClock.now + .seconds(1)
      while calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    } else { await Task.yield() }
    if invalidation == "repeat" { invalidate() }
    let stale = ["unknown", "queued", "repeat"].contains(invalidation)
    #expect(try forwards(.keyDown, repeating: true) == (!consumes && stale))
    #expect(try forwards(.keyDown, repeating: true) == (!consumes && stale))
    if invalidation == "release" { invalidate() }
    #expect(try forwards(.keyUp) == !consumes)
    #expect(try forwards(.keyDown, repeating: true))
    await Task.yield()
    #expect(try calls == (dispatched ? [#require(token)] : []))
    #expect(state.enabledModes.isEmpty)
    if kind == "system", invalidation == "valid" {
      var effects = 0
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        canPost: { true },
        runSavedSystemAction: { _ in effects += 1; return .invoked },
        secureInput: { false },
        openEditor: {}
      )
      defer { runner.stop() }
      runner.loadConfiguration(document)
      let saved = try #require(runner.legacyUserModes.generation(mode, enabled: false))
      let pid = app.processIdentifier
      #expect(try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: pid),
        matchedApplication: app,
        inactiveGeneration: saved
      ) == .succeeded)
      runner.configurationReloadFailed = true
      runner.configurationReloadFailed = false
      #expect(try await runner.run(
        id,
        origin: .keyboardTrigger(processIdentifier: pid),
        matchedApplication: app,
        inactiveGeneration: saved
      ) == .noOp)
      #expect(effects == 1 && runner.legacyUserModes.enabledModes.isEmpty)
    }
  }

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
    "continuation"
  ])
  func `reviewed identity suppresses only repeats of a forwarded physical press`(scenario: String) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = scenario == "outside" ? "org.example.Outside" : try #require(app.bundleIdentifier)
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
    let draft = try await fixture(
      competingGroup: group,
      repeatField: scenario == "repeat" ? "" : #""allowRepeat":false,"#,
      output: scenario == "different" ? #"{"key":"b"}"# : #"{"key":"g"}"#,
      preceding: scenario == "conflict" ? conflict : scenario == "continuation" ? sequence : "",
      rule: scenario == "continuation" ? #"{"allowedBundleIdentifiers":["\#(bundle)"]}"# :
        #"{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]}"#,
      modifiers: "[]"
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    #expect(file.configurations[0].groups[0].workflows.last?.importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if ["repeat", "different", "wildcard", "conflict"].contains(scenario) {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    let approved = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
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
      run: { id, _ in calls.append(id) }
    )
    if scenario == "continuation" {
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
      return
    }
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
    file.configurations[0].groups.removeLast()
    file.requiresActivationReview = false
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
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
      modifiers: #"["^"]"#
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    file = try #require(approved.file)
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["w"])
    let path = try #require(route.guardedIncomingPaths?.first)
    try #require(path.count == 2)
    #expect((route.dispatchesRepeat == true) == fixed)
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
      run: { _, _ in Issue.record("Unexpected workflow dispatch") }
    )
    let context = try #require(tap)
    func press(_ key: ConfigurationFile.ImportedKeyboardRoute.Key, expecting code: UInt16) throws {
      for down in [true, false] {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let forwarded = try #require(context.deliver(type: event.type, event: event))
        #expect(forwarded.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
      }
    }
    try press(path[0], expecting: path[0].code)
    try press(path[1], expecting: path[1].code)
    try press(path[1], expecting: #require(route.replacement?.code))
    file.configurations[0].groups[1].workflows.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == route)
    file.configurations[0].groups.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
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
    if delete { try file.removeWorkflow(at: address) }
    else { try file.setWorkflowEnabled(false, at: address) }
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

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_TIMED_REBINDING_BASELINE"] != nil))
  func `retained timed replacement matches fresh import and rewrites synthetic edges`() async throws {
    let env = ProcessInfo.processInfo.environment
    let retained = try #require(env["KC_TIMED_REBINDING_BASELINE"])
    let source = try #require(env["KC_TEST_V3_EXPORT"])
    let file = try #require(ConfigurationReader.load(from: URL(fileURLWithPath: retained)).file)
    let fresh = try #require(await ConfigurationWriter.prepareLegacyImport(from: URL(fileURLWithPath: source)).document
      .file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let active = file.approvedImportedKeyboardRoutes(layout: layout)
    var candidate = file
    var gained: Set<String> = []
    for (g, group) in file.configurations[0].groups.enumerated() {
      let timed = group.workflows.indices.filter { w in
        let row = group.workflows[w]
        return row.importedKeyboardRoute == nil && row.trigger?.source.contains(#""holdDuration""#) == true
      }
      guard !timed.isEmpty else { continue }

      var review = file
      try review.importOriginalKeyboardTriggers(in: group.id, layout: layout)
      for w in timed {
        let row = review.configurations[0].groups[g].workflows[w]
        guard let marker = row.importedKeyboardRoute, marker.replacement != nil else { continue }

        let original = try #require(fresh.configurations.flatMap(\.groups).flatMap(\.workflows)
          .first { $0.id == row.id })
        #expect(original.importedKeyboardRoute == marker && original.trigger?.source == row.trigger?.source)
        #expect(review.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
        candidate.configurations[0].groups[g].workflows[w] = row
        gained.insert(row.id)
      }
    }
    let routes = candidate.approvedImportedKeyboardRoutes(layout: layout)
    #expect(!gained.isEmpty && Set(routes.keys).subtracting(active.keys) == gained)
    #expect(active.allSatisfy { routes[$0.key] == $0.value })
    for id in gained {
      let route = try #require(routes[id])
      let root = try #require(route.keys.first)
      let target = try #require(route.replacement)
      var input = Input()
      input.rebind.replace(with: routes)
      for type in [CGEventType.keyDown, .keyUp] {
        let edge = try input.edge(
          type,
          physical: root.code,
          flags: .init(rawValue: root.flags),
          bundle: route.bundleIdentifier ?? bundle
        )
        #expect(edge?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code) && edge?.flags
          .rawValue == target.flags)
      }
    }
  }

  @Test func `workspace modifiers reserve their own side and concurrent replacements keep separate releases`(
  ) async throws {
    let workspace = #"""
    ,{"id":"space","name":"Workspace","workflows":[{"id":"space-key","name":"Toggle",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["r~"]}]}},\#
    "commands":[{"bundledCommand":{"kind":{"workspace":{"command":{"id":"space","appToggleModifiers":["@"]}}},\#
    "meta":{"id":"ws","enabled":true,"name":""}}}]}]}
    """#
    let second = #"""
    {"id":"second","name":"Second","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"h"}]}},\#
    "commands":[{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"b"}]}}},\#
    "meta":{"id":"second-step","enabled":true,"name":""}}}]},
    """#
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    for (modifier, allowed) in [("~", true), ("r~", false)] {
      let draft = try await fixture(
        competingGroup: workspace,
        repeatField: "",
        preceding: second,
        modifiers: #"["\#(modifier)","@"]"#
      )
      let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
      let routes = file.approvedImportedKeyboardRoutes(layout: layout)
      #expect((routes["w"] != nil) == allowed)
      guard allowed else { continue }

      let first = try #require(routes["w"]?.keys.first), second = try #require(routes["second"]?.keys.first)
      var input = Input()
      input.rebind.replace(with: routes)
      for (key, expected) in [(first, kVK_ANSI_D), (second, kVK_ANSI_B)] {
        let down = try input.edge(.keyDown, physical: key.code, flags: .init(rawValue: key.flags), bundle: bundle)
        #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(expected))
      }
      #expect(try input.edge(.keyDown, physical: second.code, flags: [], bundle: bundle, repeatKey: true) == nil)
      #expect(input.repeats.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [Int64(kVK_ANSI_B)])
      input.rebind.replace(with: [:])
      for (key, expected) in [(first, kVK_ANSI_D), (second, kVK_ANSI_B)] {
        let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: "other")
        #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(expected))
      }
      #expect(!input.rebind.isDraining)
    }
  }

  @Test func `workspace sequence reserves its generated modified terminal`() async throws {
    let group = #"""
    ,{"id":"space","name":"Workspace","workflows":[{"id":"seq","name":"Toggle",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"x"},{"key":"g","modifiers":["r~"]}]}},\#
    "commands":[{"bundledCommand":{"kind":{"workspace":{"command":{"id":"space","appToggleModifiers":["@"]}}},\#
    "meta":{"id":"ws","enabled":true,"name":""}}}]}]}
    """#
    let draft = try await fixture(competingGroup: group, modifiers: #"["r~","@"]"#)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test func `last global replacement excludes the app owning a sequence prefix`() async throws {
    let older = #"""
    {"id":"old","name":"Older","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}}},
    """#
    let scoped = #"""
    ,{"id":"app","name":"Scoped","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[{"id":"seq",\#
    "name":"Sequence","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]},{"key":"a"}]}}}]}
    """#
    let draft = try await fixture(competingGroup: scoped, preceding: older, rule: nil)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"]?
      .excludedBundleIdentifiers == ["org.example.Other"])
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  @Test func `scoped keypad rewrite uses the last exact row and preserves the original release`() async throws {
    let chord = ##"{"key":"#2","modifiers":["r^"]}"##
    let older = #"{"id":"old","name":"Older","trigger":{"keyboardShortcuts":{"shortcuts":[\#(chord)]}}},"#
    let apps = #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Second"]}"#
    let draft = try await fixture(
      repeatField: "",
      preceding: older,
      rule: apps,
      modifiers: #"["r^"]"#,
      key: "#2",
      commandMeta: #""delay":75,"#
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"]), key = try #require(route.keys.first)
    #expect(key.code == kVK_ANSI_Keypad2 && route.allowedBundles == ["org.example.Second", bundle])
    var input = Input()
    input.rebind.replace(with: routes)
    let flags = CGEventFlags(rawValue: key.flags)
    for (app, observed) in [(bundle, flags.subtracting(.maskNumericPad)), ("other", flags)] {
      let miss = try input.edge(.keyDown, physical: key.code, flags: observed, bundle: app)
      #expect(miss?.getIntegerValueField(.keyboardEventKeycode) == Int64(key.code) && !input.rebind.isDraining)
      _ = try input.edge(.keyUp, physical: key.code, flags: [], bundle: app)
    }
    let down = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_D) && down?.flags == targetFlags)
    #expect(try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle, repeatKey: true) == nil)
    #expect(input.repeats.map(\.flags) == [targetFlags])
    let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: "elsewhere")
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_D) && !input.rebind.isDraining)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
    let continuation = #"""
    ,{"id":"other","name":"Sequence","workflows":[{"id":"seq","name":"Other",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"x"},\#(chord)]}}}]}
    """#
    let blocked = try await fixture(competingGroup: continuation, modifiers: #"["r^"]"#, key: "#2")
    #expect(blocked.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test func `keypad Enter matches v3 function fallbacks only inside the approved app`() async throws {
    let draft = try await fixture(modifiers: #"["r^"]"#, key: "⌅")
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let key = try #require(routes["w"]?.keys.first)
    let canonical = CGEventFlags(rawValue: key.flags)
    let noFn = canonical.subtracting(.maskSecondaryFn)
    let extra = CGEventFlags(rawValue: 1 << 25)
    var input = Input()
    input.rebind.replace(with: routes)
    for (app, flags, wins) in [
      (bundle, noFn, true),
      (bundle, canonical.union(extra), true),
      (bundle, noFn.union(extra), false),
      (bundle, noFn.union(.maskShift), false),
      (
        "other",
        noFn,
        false
      )
    ] {
      let expected = wins ? Int64(kVK_ANSI_D) : Int64(key.code)
      let down = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: app)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == expected && input.rebind.isDraining == wins)
      let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: "other")
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == expected && !input.rebind.isDraining)
    }
  }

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
      siblingFirst: !timed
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
    try file.setCommandEnabled(
      true,
      commandID: "unused",
      at: .init(configurationID: "c", groupID: "g", workflowID: "w")
    )
    let edited = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let reapproved = try #require(await ConfigurationWriter.prepareActivationApproval(in: edited).document.file)
    #expect(reapproved.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  func fixture(
    competingGroup: String = "",
    repeatField: String = #""allowRepeat":false,"#,
    output: String = #"{"key":"d","modifiers":["@"]}"#,
    preceding: String = "",
    rule: String? = #"{"allowedBundleIdentifiers":["org.example.Source"]}"#,
    modifiers: String = #"["fn"]"#,
    key: String = "g",
    commandMeta: String = "",
    sibling: String? = nil,
    siblingFirst: Bool = false
  ) async throws -> ConfigurationWriter.LegacyImport {
    let trigger = #"{"keyboardShortcuts":{\#(repeatField)"shortcuts":[{"key":"\#(key)","modifiers":\#(modifiers)}]}}"#
    let command = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(output)]}}},\#
    "meta":{\#(commandMeta)"id":"step","enabled":true,"name":"Replace"}}}
    """#
    let ruleField = rule.map { #""rule":\#($0),"# } ?? ""
    let commands = sibling.map { siblingFirst ? $0 + "," + command : command + "," + $0 } ?? command
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Scoped",\#(ruleField)"workflows":[\#(preceding){"id":"w",\#
    "name":"Replace","trigger":\#(trigger),"commands":[\#(commands)]}]}\#(competingGroup)]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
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
      transform: decorate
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
    for (scope, secure, eligible, pid) in [
      (bundle, true, true, 0),
      (bundle, false, false, 0),
      (bundle, false, true, 99),
      ("org.example.Other", false, true, 0)
    ] {
      let miss = try input.edge(
        .keyDown,
        physical: source,
        flags: sourceFlags,
        bundle: scope,
        secure: secure,
        mayBegin: eligible,
        pid: Int64(pid)
      )
      #expect(miss?.getIntegerValueField(.keyboardEventKeycode) == Int64(source) && !input.rebind.isDraining)
      #expect(try input.edge(.keyDown, physical: source, flags: [], bundle: scope, repeatKey: true) != nil)
    }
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
        rule: #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Other"]}"#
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
