import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
@testable import WindowFeature
import WorkflowRuntime

@MainActor
struct LegacyKeyboardMigrationTests {
  private let open = #"{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"cmd","enabled":true,"name":"Open"}}}"#
  private let space = #"{"key":"Space","modifiers":["fn"]}"#
  private let scope = "org.example.Source"

  private func row(_ id: String, _ keys: String, command: String? = nil, options: String = "") -> String {
    #"{ "id":"\#(id)", "name":"Open", "commands":[\#(command ?? open)], "trigger":{"keyboardShortcuts":{\#(options)"shortcuts":[\#(keys)]}} }"#
  }

  private func imported(_ rows: [String], bundle: String? = nil) async throws -> ConfigurationWriter.LegacyImport {
    let json = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle ?? scope)"]},"workflows":[\#(rows.joined(separator: ","))]}]}]"#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }

  @Test func `unsupported built-ins do not acquire a trigger or expose a shadowed repeat action`() async throws {
    func builtin(_ id: String, _ key: String, _ kind: String, passthrough: Bool = false) -> String {
      row(id, #"{"key":"\#(key)"}"#,
          command: #"{"builtInCommand":{"kind":{\#(kind)},"meta":{"id":"step","name":"Action","enabled":true}}}"#,
          options: passthrough ? #""passthrough":true,"# : "")
    }
    let repeatKind = #""repeatLastWorkflow":{}"#
    let draft = try await imported([
      builtin("repeat", "g", repeatKind),
      builtin("shadowed", "q", repeatKind),
      builtin("record", "q", #""macro":{"action":{"id":"a","kind":{"record":{}}}}"#),
      builtin("remove", "r", #""macro":{"action":{"id":"b","kind":{"remove":{}}}}"#),
      builtin("switcher", "w", #""windowSwitcher":{}"#),
      builtin("missing", "n", #""userMode":{"action":"enable","mode":{"id":"unknown","name":"Missing","isEnabled":true}}"#, passthrough: true),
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
    #expect(one.first == .init(keyCode: UInt16(kVK_Space), flags: CGEventFlags([.maskNonCoalesced, .maskSecondaryFn]).rawValue))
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
  func `scoped two stroke shortcuts dispatch pairs and approved menus without fallback`(remappedControl: Bool, approvedMenu: Bool) async throws {
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"},{"key":"d","modifiers":["@"]},{"key":"g"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}"#
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Close"},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Close"}}]}}"#
    let root = #"{"key":"w","modifiers":["^"]}"#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let draft = try await imported([
      row("plain", root + #",{"key":"h"}"#, command: output, options: #""allowRepeat":false,"#),
      row("held-modifier", root + #",{"key":"h","modifiers":["^"]}"#, command: output, options: #""allowRepeat":false,"#),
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
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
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
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true },
                               recordAction: { delivered.append($0) }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: { id, pid in
      do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
      catch { Issue.record(error) }
    }, runMatchedMenu: { id, target in
      #expect(target == app)
      do {
        #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
                                     matchedApplication: target) == .succeeded)
      } catch { Issue.record(error) }
    })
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

  @Test(arguments: [#"{"key":"o","modifiers":["r~"]}"#, #"{"key":"⎋","modifiers":["fn"]},{"key":"v","modifiers":["fn"]}"#])
  func `literal text shortcuts target the captured app and never submit`(keys: String) async throws {
    let text = #"{"textCommand":{"kind":{"insertText":{"_0":{"input":"ø","mode":"Typing","actions":[],"meta":{"id":"t","name":"Letter","enabled":true}}}}}}"#
    let submit = text.replacingOccurrences(of: #""actions":[]"#, with: #""actions":["insertEnter"]"#)
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let draft = try await imported([row("letter", keys, command: text), row("submit", #"{"key":"f","modifiers":["@"]}"#, command: submit)],
                                   bundle: #require(app.bundleIdentifier))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var candidate = try #require(draft.document.file)
    try candidate.importOriginalKeyboardTriggers(in: "g", layout: layout)
    let document = try ConfigurationReader.parse(JSONEncoder().encode(candidate))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(routes["submit"] == nil)
    let route = try #require(routes["letter"])
    #expect(route.textDigest != nil)
    var delivered: [String] = []
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true }, recordAction: { action in
      guard case let .text(insertion) = action else { Issue.record("Unexpected action"); return }

      delivered.append(insertion.input)
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("letter", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Missing application target") }, runMatchedMenu: { id, target in
                       do {
                         _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier), matchedApplication: target)
                       } catch { Issue.record(error) }
                     })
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

  @Test(arguments: ["menu", "text", "key"])
  func `serial keyboard pairs require explicit review and a successful first step`(kind: String) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    func key(_ id: String, _ label: String) -> String {
      #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(label)"}]}}},"meta":{"id":"\#(id)","name":"Key","enabled":true}}}"#
    }
    let first = switch kind {
    case "menu": #"{"menuBarCommand":{"meta":{"id":"start","name":"Menu","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Select All"}}]}}"#
    case "text": #"{"textCommand":{"kind":{"insertText":{"_0":{"input":"()","mode":"Typing","actions":[],"meta":{"id":"start","name":"Insert","enabled":true}}}}}}"#
    default: key("start", "a")
    }
    func pair(_ id: String, _ trigger: String, _ output: String, execution: String = "serial") -> String {
      row(id, #"{"key":"\#(trigger)","modifiers":["@"]}"#, command: first + "," + key("end", output), options: #""allowRepeat":false,"#)
        .replacingOccurrences(of: #""name":"Open""#, with: #""name":"Open","execution":"\#(execution)""#)
    }
    let draft = try await imported([pair("pair", "g", "←"), pair("submit", "b", "↩"), pair("parallel", "m", "←", execution: "concurrent")],
                                   bundle: app.bundleIdentifier)
    let before = try #require(draft.document.file)
    #expect(!before.hasImportedKeyboardRoutes)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    #expect(pending.file?.requiresActivationReview == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == ["pair"] && routes["pair"]?.keyboardPairDigest != nil)
    let signature = try #require(routes["pair"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other", at: .zero).match == .noMatch)
    #expect(session.keyDown(signature, isRepeat: false, bundle: app.bundleIdentifier, at: .milliseconds(1)).match == .exact("pair"))
    #expect(session.keyDown(signature, isRepeat: true, bundle: app.bundleIdentifier, at: .milliseconds(2)).match != .exact("pair"))
    var recorded: [String] = []
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true }, recordAction: { action in
      switch action {
      case .originalMenuBar: recorded.append("menu")
      case .text: recorded.append("text")
      case let .keyboardSequence(sequence): recorded.append(sequence.meta.id == "end" ? "end" : "key")
      default: Issue.record("Unexpected action")
      }
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("pair", origin: origin) }
    #expect(try await runner.run("pair", origin: origin, matchedApplication: app) == .succeeded)
    #expect(recorded == [kind, "end"])

    var current: NSRunningApplication? = app
    var count = 0
    let moved = ServiceRunner(frontmostApplication: { current }, hasAccessibility: { true }, canPost: { true }, recordAction: { _ in
      count += 1
      current = nil
    }, openEditor: {})
    defer { moved.stop() }
    moved.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.workflowFailed) {
      try await moved.run("pair", origin: origin, matchedApplication: app)
    }
    #expect(count == 1)

    guard kind != "text" else { return }

    var posts = 0
    let failed = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true },
                               pickOriginalMenuBar: { _, _ in false }, postKeyboardSequence: { _, _, _ in posts += 1; return false }, openEditor: {})
    defer { failed.stop() }
    failed.loadConfiguration(approved)
    #expect(try await failed.run("pair", origin: origin, matchedApplication: app) == .noOp)
    #expect(posts == (kind == "key" ? 1 : 0))
  }

  @Test func `global key pairs yield to scoped claims and reject competing global roots`() async throws {
    let key = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"}]}}},"meta":{"id":"first","name":"Key","enabled":true}}}"#
    let trigger = #"{"key":"g","modifiers":["@"]}"#
    let pair = row("pair", trigger, command: key + "," + key.replacingOccurrences(of: "first", with: "second"), options: #""allowRepeat":false,"#)
    let draft = try await imported([pair, row("blocked", trigger, options: #""passthrough":true,"#)])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.document.file)
    var global = file.configurations[0].groups[0].workflows.removeFirst()
    global.execution = "serial"
    file.configurations[0].groups.append(.init(id: "global", name: "Global", symbol: "", color: "", isEnabled: true, workflows: [global]))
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
  func `reviewed pairs repeat only the held terminal and reserve unavailable siblings`(length: Int, remappedControl: Bool) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let menu = #"{"menuBarCommand":{"meta":{"id":"start","name":"Menu","enabled":true,"delay":10},"tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Select All"}}]}}"#
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"l","modifiers":["@"]},{"key":"→"}]}}},"meta":{"id":"end","name":"Keys","enabled":true}}}"#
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
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { event in
      if remappedControl, let flags = ModifierRemapInput.control.replacingPressedState(in: event.event.flags, with: true) {
        event.event.flags = flags
      }
      return true
    }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var actions: [String] = []
    var completed = 0
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true },
                               pickOriginalMenuBar: { menu, _ in
                                 #expect(menu.meta.delay == 10)
                                 actions.append("menu")
                                 return true
                               },
                               postKeyboardSequence: { sequence, _, _ in
                                 actions += sequence.layoutPlayback?.keys.map(\.label) ?? []
                                 return true
                               }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Missing captured target") }, runMatchedMenu: { id, target in
                       defer { completed += 1 }
                       do { _ = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier), matchedApplication: target) }
                       catch { Issue.record(error) }
                     })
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
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","name":"Done","enabled":true,"notification":"capsule"},"tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"Copy Link"}}]}}"#
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let draft = try await imported([row("menu", #"{"key":"s","modifiers":["r@"]}"#, command: menu)], bundle: bundle)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    var events: [SavedCommandNotification.Event] = []
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true },
                               presentNotification: { _, event in events.append(event); return true },
                               pickOriginalMenuBar: { _, _ in picked }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let result = try await runner.run("menu", origin: .keyboardTrigger(processIdentifier: app.processIdentifier), matchedApplication: app)
    #expect(result == (picked ? .succeeded : .noOp))
    #expect(events == (picked ? [.success("Done")] : []))
  }

  @Test(arguments: ["", #""allowRepeat":true,"#, #""allowRepeat":false,"#])
  func `scoped menu dispatches once to the captured application regardless of saved repeat`(options: String) async throws {
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},{"menuItems":{"name":"Choose","fallbackName":"Select"}}]}}"#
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
    let runner = ServiceRunner(frontmostApplication: { NSRunningApplication(processIdentifier: app.processIdentifier) }, hasAccessibility: { true },
                               isApplicationRunning: { _ in true },
                               pickOriginalMenuBar: { command, target in
                                 picks.append((command, target))
                                 return true
                               }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner.run("menu", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
                                 matchedApplication: app) == .succeeded)
    #expect(picks.count == 1)
    picks.removeAll()

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { id, pid in
                       do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
                       catch { Issue.record(error) }
                     }, runMatchedMenu: { id, target in
                       do {
                         #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier),
                                                      matchedApplication: target) == .succeeded)
                       } catch { Issue.record(error) }
                     })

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
    let deadline = ContinuousClock.now + .seconds(2)
    while picks.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    #expect(picks.count == 1)
    #expect(picks.first?.0.tokens == [.menuItem(name: "File"), .menuItems(name: "Choose", fallbackName: "Select")])
    #expect(picks.first?.1 == app)

    try await Task.sleep(for: .milliseconds(50))
    let otherApp = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier != app.processIdentifier && !$0.isTerminated })
    let switchedRunner = ServiceRunner(frontmostApplication: { otherApp }, hasAccessibility: { true },
                                       pickOriginalMenuBar: { _, _ in Issue.record("Picked after app switch"); return true },
                                       openEditor: {})
    defer { switchedRunner.stop() }
    switchedRunner.loadConfiguration(approved)
    #expect(try await switchedRunner.run("menu", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
                                         matchedApplication: app) == .noOp)
    #expect(picks.count == 1)
    let noFrontmostRunner = ServiceRunner(frontmostApplication: { nil }, hasAccessibility: { true },
                                          pickOriginalMenuBar: { _, _ in Issue.record("Picked with no frontmost app"); return true },
                                          openEditor: {})
    defer { noFrontmostRunner.stop() }
    noFrontmostRunner.loadConfiguration(approved)
    #expect(try await noFrontmostRunner.run("menu", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
                                            matchedApplication: app) == .noOp)
    #expect(picks.count == 1)
    let terminatedRunner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true },
                                         isApplicationRunning: { _ in false },
                                         pickOriginalMenuBar: { _, _ in Issue.record("Picked after process termination"); return true },
                                         openEditor: {})
    defer { terminatedRunner.stop() }
    terminatedRunner.loadConfiguration(approved)
    #expect(try await terminatedRunner.run("menu", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
                                           matchedApplication: app) == .noOp)
    #expect(picks.count == 1)
    #expect(try await runner.run("menu", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
                                 matchedApplication: app) == .succeeded)
    #expect(picks.count == 2)
  }

  @Test(arguments: [true, false], [true, false])
  func `reviewed menus preserve passthrough repeat and prefix timing`(repeats: Bool, passthrough: Bool) async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let menu = #"{"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Choose"}}]}}"#
    let chord = passthrough && !repeats ? #"{"key":"⎋"}"# : #"{"key":"g","modifiers":["r@"]}"#
    let options = (passthrough ? #""passthrough":true,"# : #""holdDuration":0.1,"#) + (repeats ? "" : #""allowRepeat":false,"#)
    let draft = try await imported([
      row("exact", chord, command: menu, options: options),
      row("prefix", #"{"key":"b"},{"key":"c"}"#, command: menu, options: #""holdDuration":0.1,"allowRepeat":false,"#),
      row("invalid", #"{"key":"v","modifiers":["@"]}"#, command: menu, options: #""holdDuration":true,"#),
      row("pass", #"{"key":"x","modifiers":["@"]}"#, command: menu, options: #""holdDuration":0.1,"passthrough":true,"#),
      row("numeric", #"{"key":"z","modifiers":["@"]}"#, command: menu, options: #""passthrough":1,"#),
    ], bundle: bundle)
    var file = try #require(draft.document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    #expect(file.requiresActivationReview)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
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
    #expect(session.keyDown(prefix.keys[1].signature, isRepeat: false, bundle: bundle, at: .seconds(1) + .milliseconds(delay)).match == .exact("prefix"))

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var picks: [String] = []
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Missing captured target") }, runMatchedMenu: { id, target in
                       #expect(target == app)
                       picks.append(id)
                     })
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
    let staged = open.replacingOccurrences(of: #""action":"open""#, with: #""action":"open","modifiers":["addToStage"]"#)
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
      row("script", space + #",{"key":"s"}"#, command: #"{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo fixture"}},"meta":{"id":"s","name":"Script","enabled":true}}}"#),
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

  @Test func `ordinary focus action is routed only after separate approval`() async throws {
    let focus = #"{"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"step","enabled":true,"name":"Focus"}}}"#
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
    #expect(session.keyDown(.init(keyCode: expected.keyCode, flags: CGEventFlags.maskCommand.rawValue),
                            isRepeat: false, bundle: scope)
        .match == .noMatch)
    #expect(session.keyDown(expected, isRepeat: false, bundle: scope).match == .exact("focus"))
    #expect(try active.workflowForRun("focus").importedOriginalWindowFocus?.kind == .moveFocusToNextWindowGlobal)
  }

  @Test func `original destination survives import approval match and ordinary dispatch`() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let finder = #""application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"#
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
    let browser = #""application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari","path":"/Applications/Safari.app"},"#
    let open = #"{"openCommand":{\#(browser)"path":"\#(path)","meta":{"id":"on","name":"Open","enabled":true}}}"#
    let first = #"{"key":"l","modifiers":["fn"]}"#
    let global = row("web", first + #",{"key":"j"}"#, command: open)
    let scoped = row("other", first + #",{"key":"p"}"#, options: #""passthrough":true,"#)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Websites","workflows":[\#(global)]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]"#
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

      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: front.processIdentifier)) == .succeeded)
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
    let browser = #""application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari","path":"/Applications/Safari.app"},"#
    let destination = #"{"openCommand":{\#(browser)"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}"#
    let slash = #"{"key":"/"}"#
    let global = row("global", #"{"key":"l","modifiers":["fn"]},"# + slash, command: destination)
    let scoped = row("held", slash + #",{"key":"j"}"#, command: destination, options: #""allowRepeat":false,"holdDuration":0.2,"#)
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(incoming ? global : "")]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]"#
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
      #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: scope, at: .milliseconds(10)).match == .exact("global"))
    } else {
      let route = try #require(routes["held"])
      let delay = try #require(route.prefixHoldMilliseconds)
      #expect(session.keyDown(route.keys[0].signature, isRepeat: false, bundle: scope, at: .zero).match == .partial)
      #expect(session.keyDown(route.keys[1].signature, isRepeat: false, bundle: scope, at: .milliseconds(delay + 1)).match == .exact("held"))
    }
  }

  @Test(arguments: [false, true])
  func `scoped menu pairs coexist with triples on the same root`(overlap: Bool) async throws {
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Close"},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Close"}}]}}"#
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
    func stroke(_ key: ConfigurationFile.ImportedKeyboardRoute.Key, bundle: String? = nil) -> KeyboardTriggers.Decision {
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
  func `held Slash imports only where a reviewed shared prefix reserves Slash`(keepPartial: Bool, generated: Bool) async throws {
    let app = try #require(NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && $0.bundleIdentifier != nil })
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
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"t","modifiers":["$","@"]}]}}},"meta":{"id":"send","name":"Send","enabled":true}}}"#
    let held = row("held", slash + #",{"key":"j"}"#, command: generated ? output : url, options: options)
    let excluded = generated ? "," + row("local", space + #",{"key":"d"}"#, command: #"{"futureCommand":{}}"#) : ""
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(sibling),\#(blocked)]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(held)\#(excluded)]}]}]"#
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
    let approval = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
    file = try #require(approval.document.file)
    var rules: [KeyboardTriggers.Rule] = []
    let routes = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    if generated, !keepPartial {
      #expect(routes["held"] == nil)
      return
    }
    let route = try #require(routes["held"])
    if generated {
      #expect(route.generatedKeyboardSequence?.layoutPlayback?.keys == [.init(label: "t", modifiers: [.shift, .command])])
    }
    let preceding = try #require(generated ? route.guardedPrecedingKeys?.first : route.requiredSharedPrecedingKey)
    #expect(preceding == routes["folder"]?.keys.first)
    let key = route.keys[0].signature
    let shared = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    #expect(shared.reservesContinuation(preceding.signature, followedBy: key, bundle: scope, canRunWorkflow: { $0 == "folder" }) == !generated)
    #expect(!shared.reservesContinuation(preceding.signature, followedBy: key, bundle: scope, canRunWorkflow: { _ in false }))
    var standalone = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(standalone.keyDown(key, isRepeat: false, bundle: "org.example.Other", at: .zero).match == .noMatch)
    #expect(standalone.keyDown(key, isRepeat: false, bundle: scope, at: .zero).match == .partial)
    let delay = try #require(route.prefixHoldMilliseconds)
    let leaf = route.keys[1].signature
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 1)).match == .exact("held"))
    _ = standalone.keyUp(leaf, at: .milliseconds(delay + 2))
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 3)).match == .exact("held"))
    if generated {
      _ = standalone.keyUp(leaf, at: .milliseconds(delay + 3))
      #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 4)).match == .exact("held"))
      var calls = 0
      let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true }, recordAction: { action in
        guard case let .keyboardSequence(sequence) = action else { Issue.record("Unexpected action"); return }

        #expect(sequence == route.generatedKeyboardSequence)
        calls += 1
      }, openEditor: { Issue.record("Unexpected editor") })
      defer { runner.stop() }
      runner.loadConfiguration(approval.document)
      #expect(try await runner.run("held", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
      #expect(calls == 1)
    }
    _ = standalone.keyUp(key, at: .milliseconds(delay + 4))
    #expect(standalone.keyDown(leaf, isRepeat: false, bundle: scope, at: .milliseconds(delay + 5)).match == .noMatch)

    file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["held"] == nil)
  }

  @Test(arguments: [false, true])
  func `only the last exact global menu claimant can run`(unsupportedWinner: Bool) async throws {
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Close"}}]}}"#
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

  @Test(arguments: [false, true])
  func `a workspace chord only reserves menu chords with its required modifiers`(includesFn: Bool) async throws {
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","enabled":true,"name":"Continue"},"tokens":[{"menuItem":{"name":"Debug"}},{"menuItem":{"name":"Continue"}}]}}"#
    let workspace = #"{"bundledCommand":{"kind":{"workspace":{"command":{"id":"workspace","applications":[],"appToggleModifiers":["r$"],"hideOtherApps":false}}},"meta":{"id":"workspace-command","name":"Workspace","enabled":true}}}"#
    let workspaceKeys = #"{"key":"4","modifiers":["fn"]}"#
    let menuKeys = includesFn ? #"{"key":"4","modifiers":["r$","fn"]}"# : #"{"key":"4","modifiers":["r$","r@"]}"#
    let draft = try await imported([row("workspace", workspaceKeys, command: workspace), row("menu", menuKeys, command: menu)])
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let edit = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: edit.document).document
    let file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    try #require(Set(routes.keys) == (includesFn ? [] : ["menu"]))
    if includesFn { return }

    let signature = try #require(routes["menu"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: "org.example.Other").match == .noMatch)
    #expect(session.keyDown(signature, isRepeat: false, bundle: scope).match == .exact("menu"))
  }

  @Test func `menu chord is withheld when it also completes a global sequence`() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let browser = #""application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari","path":"/Applications/Safari.app"},"#
    let destination = #"{"openCommand":{\#(browser)"path":"https://example.invalid","meta":{"id":"open","name":"Open","enabled":true}}}"#
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Close"}}]}}"#
    let leaf = #"{"key":"j"}"#
    let global = row("web", #"{"key":"l","modifiers":["fn"]},"# + leaf, command: destination)
    let scoped = row("menu", leaf, command: menu)
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Websites","workflows":[\#(global)]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(scoped)]}]}]"#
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

  @Test func `a global menu completes an owned sequence but cannot arm it`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let folder = #"{"openCommand":{"path":"\#(dir.path)","meta":{"id":"folder","name":"Folder","enabled":true}}}"#
    let menu = #"{"menuBarCommand":{"meta":{"id":"m","name":"Choose","enabled":true},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Choose"}}]}}"#
    let owner = row("owner", space + #",{"key":"c"},{"key":"b"}"#, command: folder)
    let leaf = row("leaf", space + #",{"key":"c"},{"key":"d"}"#, command: menu)
    let local = row("local", space + #",{"key":"e"}"#, command: menu)
    let conflict = row("conflict", space + #",{"key":"c"}"#, command: menu)
    let leader = row("leader", #"{"key":"c"},{"key":"f"}"#,
                     command: #"{"openCommand":{"path":"https://example.invalid","meta":{"id":"url","name":"Open","enabled":true}}}"#,
                     options: #""leaderKey":true,"allowRepeat":false,"#)
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(owner),\#(leaf)]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[\#(local),\#(leader)]},{"id":"o","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[\#(conflict)]}]}]"#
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
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: edited.document).document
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
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: bundle, canRunWorkflow: { $0 == "leaf" }).disposition == .passThrough)
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: "org.example.Other").disposition == .passThrough)
    let localKey = try #require(routes["local"]?.keys.last?.signature)
    #expect(session.receiveDecision(root, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    #expect(session.receiveDecision(localKey, at: .zero, frontmostBundleIdentifier: bundle).match == .exact("local"))
    for key in route.keys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    }
    #expect(session.receiveDecision(route.keys[2].signature, at: .zero, frontmostBundleIdentifier: bundle, canRunWorkflow: { $0 != "leaf" }).match == .unavailable)
    let folderKeys = try #require(routes["owner"]?.keys)
    for key in folderKeys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: bundle).match == .partial)
    }
    #expect(session.receiveDecision(folderKeys[2].signature, at: .zero, frontmostBundleIdentifier: bundle).match == .unavailable)
    for key in route.keys.prefix(2) {
      #expect(session.receiveDecision(key.signature, at: .zero, frontmostBundleIdentifier: "org.example.Global").match == .partial)
    }
    #expect(session.receiveDecision(route.keys[2].signature, at: .zero, frontmostBundleIdentifier: "org.example.Global").match == .exact("leaf"))

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var picks: [String] = []
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Unexpected fallback") }, runMatchedMenu: { id, target in
                       #expect(target == app)
                       picks.append(id)
                     })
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

  private func playbackKeyboard(
    _ app: NSRunningApplication, post: @escaping (CGEvent) -> Void = { _ in Issue.record("Unexpected keyboard output") },
    buttonWindow: @escaping (pid_t) -> CGWindowID? = { _ in nil },
  ) throws -> (KeyboardActivation, MachPortSystem.EventTap.Context) {
    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false },
    buttonWindow: buttonWindow, postReplay: { _, _ in Issue.record("Unexpected replay") }, postPlaybackEvent: { event, _, _ in post(event) })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    return try (keyboard, #require(tap))
  }

  @Test func `scoped button captures the original window once and requires explicit review`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let button = #"{"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},"properties":["description"],"value":"Fixture"}],"meta":{"id":"press","enabled":true,"name":"Press"}}}"#
    let draft = try await imported([
      row("button", #"{"key":"o","modifiers":["r@"]}"#, command: button),
      row("wildcard", #"{"key":"b","modifiers":["r@"]}"#, command: button.replacingOccurrences(of: "button", with: "*")),
      row("bare", #"{"key":"c"}"#, command: button),
    ], bundle: bundle)
    #expect(draft.document.file?.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var file = try #require(approved.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(Set(routes.keys) == ["button"])
    let key = try #require(routes["button"]?.keys.first)
    file.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(button.replacingOccurrences(of: "Fixture", with: "Changed"))
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["button"] == nil)
    var window: CGWindowID? = 42
    let (keyboard, tap) = try playbackKeyboard(app, buttonWindow: { _ in window })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var captured: [CGWindowID] = []
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Missing window") }, runButton: { id, target, value in
                       #expect(id == "button" && target == app)
                       captured.append(value)
                     })
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    #expect(tap.deliver(type: .keyDown, event: event) == nil)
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

  @Test func `standalone playback distinguishes exact press from inherited edges and requires review`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a","modifiers":["r$"]},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}"#
    let once = #""allowRepeat":false,"#
    func chord(_ key: String) -> String { #"{"key":"\#(key)","modifiers":["r@"]}"# }
    let draft = try await imported([
      row("play", chord("g"), command: output, options: once),
      row("repeat", chord("h"), command: output),
      row("unknown", chord("i"), command: output.replacingOccurrences(of: #""b""#, with: #""unresolved-key""#), options: once),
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
    changed.configurations[0].groups[0].rule = .init(#"{"allowedBundleIdentifiers":["\#(bundle)","org.example.other"]}"#)
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"]?.allowedBundles.count == 2)
    changed = try #require(approved.file)
    changed.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init(output.replacingOccurrences(of: "Playback", with: "Changed"))
    #expect(changed.approvedImportedKeyboardRoutes(layout: layout)["play"] == nil)
    changed = try #require(approved.file)
    try changed.setCommandEnabled(false, commandID: "keys", at: .init(configurationID: "c", groupID: "g", workflowID: "play"))
    #expect(changed.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == nil)
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [Command.KeyboardSequence] = []
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true },
                               postKeyboardSequence: { sequence, _, target in
                                 #expect(target == app)
                                 deliveries.append(sequence)
                                 return true
                               }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play", origin: origin) }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("repeat", origin: origin, matchedApplication: app) }
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Missing captured target") }, runMatchedMenu: { id, target in
                       do { _ = try await runner.run(id, origin: origin, matchedApplication: target) }
                       catch { Issue.record(error) }
                     })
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
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"↓"},{"key":"↓"}]}}},"meta":{"id":"keys","enabled":true,"name":"Page"}}}"#
    let draft = try await imported([row("page", #"{"key":"j","modifiers":["^"]}"#, command: output)], bundle: app.bundleIdentifier)
    let pending = try await ConfigurationWriter.prepareEdit(in: draft.document) {
      try $0.importOriginalKeyboardTriggers(in: "g", layout: layout)
    }.document
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    let key = try #require(approved.file?.approvedImportedKeyboardRoutes(layout: layout)["page"]?.keys.first)
    var posted: [CGEvent] = []
    let (keyboard, context) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    func reload() {
      keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                       run: { _, _ in Issue.record("Unexpected queued tap") },
                       runMatchedMenu: { _, _ in Issue.record("Unexpected queued tap") })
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
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == kVK_DownArrow && $0.flags.contains(.maskNumericPad) })
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    _ = context.deliver(type: .keyDown, event: event)
    #expect(posted.count == 6)
  }

  @Test func `playback guards one global incoming path across duplicate claims and modifier changes`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"},{"key":"b"}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}"#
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
    file.configurations[0].groups.append(.init(id: "global", name: "Global", symbol: "", color: "", isEnabled: true, workflows: Array(paths.prefix(2))))
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    file.requiresActivationReview = false
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["play"])
    #expect(route.guardedIncomingPaths?.map { $0.map(\.display) } == [["fn m", "@ j"]])
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let (keyboard, context) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var delivered: [String] = []
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Unexpected dispatch") }, runMatchedMenu: { id, _ in delivered.append(id) })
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

  @Test func `scoped playback overrides a shared global leaf without releasing unavailable siblings`() async throws {
    let root = #"{"key":"m","modifiers":["fn"]}"#
    let chord = root + #",{"key":"j","modifiers":["fn"]}"#
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(chord)]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}"#
    let text = #"{"textCommand":{"kind":{"insertText":{"_0":{"input":"ø","mode":"Typing","actions":[],"meta":{"id":"t","name":"Letter","enabled":true}}}}}}"#
    let draft = try await imported([
      row("scoped", chord, command: output.replacingOccurrences(of: #""j""#, with: #""a""#), options: #""allowRepeat":false,"#),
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
    file.configurations[0].groups.append(.init(id: "global", name: "Global", symbol: "", color: "", isEnabled: true, workflows: globals))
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
    #expect(session.receiveDecision(first, at: .zero, frontmostBundleIdentifier: other, canRunWorkflow: { $0 == "leaf" }).disposition == .passThrough)
    for app in [other, scope, "org.example.Second"] {
      #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: app) == .partial)
      #expect(session.receive(last, at: .zero, frontmostBundleIdentifier: app) == .exact(app == other ? "leaf" : "scoped"))
    }
    let blocked = try #require(rules.first { $0.workflowID == "blocked" }?.continuation.first)
    #expect(session.receive(first, at: .zero, frontmostBundleIdentifier: scope) == .partial)
    #expect(session.receive(blocked, at: .zero, frontmostBundleIdentifier: scope) == .unavailable)

    let app = try #require(NSWorkspace.shared.frontmostApplication)
    var posted: [CGEvent] = []
    let (keyboard, context) = try playbackKeyboard(app) { posted.append($0) }
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let approved = try ConfigurationReader.parse(JSONEncoder().encode(file))
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Unexpected queued playback") },
                     runMatchedMenu: { _, _ in Issue.record("Unexpected queued playback") })
    for (key, type, repeating) in [(first, CGEventType.keyDown, false), (first, .keyUp, false),
                                   (last, .keyDown, false), (last, .keyDown, true), (last, .keyUp, false)]
    {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.keyCode, keyDown: type == .keyDown))
      event.flags = .init(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
      #expect(context.deliver(type: type, event: event) == nil)
    }
    #expect(posted.map(\.type) == [.keyDown, .keyDown, .keyDown, .keyDown, .keyUp, .keyUp])
    #expect(posted.map { $0.getIntegerValueField(.keyboardEventKeycode) } == (leaf.keys + leaf.keys + leaf.keys).map { Int64($0.code) })
    #expect(posted.allSatisfy { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 })
    file.configurations[0].groups[1].workflows.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["leaf"] == nil)
  }

  @Test func `shared generated shortcut repeats only while its terminal key is held`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let output = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"h","modifiers":["$","@"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Playback"}}}"#
    let targets = [row("open", space + #",{"key":"g"}"#), row("other", space + #",{"key":"k"}"#)]
    let scoped = row("generated", space + #",{"key":"h"}"#, command: output)
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(targets.joined(separator: ","))]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)","org.example.Other"]},"workflows":[\#(scoped)]}]}]"#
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
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [Command.KeyboardSequence] = []
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true }, recordAction: { action in
      if case let .keyboardSequence(sequence) = action { deliveries.append(sequence) }
      else { Issue.record("Unexpected non-keyboard action") }
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    var completed = 0
    keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: { id, pid in
      #expect(id == "generated" && pid == app.processIdentifier)
      do {
        #expect(try await runner.run(id, origin: origin) == .succeeded)
        completed += 1
      } catch { Issue.record(error) }
    })
    let context = try #require(tap)
    func send(_ type: CGEventType, _ key: ConfigurationFile.ImportedKeyboardRoute.Key, repeatDown: Bool = false) throws -> Bool {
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

  @Test(arguments: [1, 2, 3])
  func `scoped menu dispatch preserves ownership of its exact path`(strokes: Int) async throws {
    let sequence = strokes > 1
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let menu = #"{"menuBarCommand":{"meta":{"id":"menu","name":"Close","enabled":true},"tokens":[{"menuItem":{"name":"File"}},{"menuItem":{"name":"Close"}}]}}"#
    let prefix = #"{"key":"a","modifiers":["fn"]},"#
    let leaf = #"{"key":"x","modifiers":["fn"]}"#
    let targets = [row("open", prefix + leaf), row("other", prefix + #"{"key":"z","modifiers":["fn"]}"#)]
    let reserved = row("reserved", prefix + leaf, command: menu)
    let menuPath = switch strokes {
    case 3: prefix + #"{"key":"-"},"# + leaf
    case 2: prefix + leaf
    default: leaf
    }
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Global","workflows":[\#(targets.joined(separator: ","))]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[\#(row("menu", menuPath, command: menu))]},{"id":"r","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[\#(reserved)]}]}]"#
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
    #expect(matcher.decide(open.keys[0].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle).match == .partial)
    if strokes == 3 {
      #expect(matcher.decide(menuRoute.keys[1].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle).match == .partial)
    }
    #expect(matcher.decide(open.keys[1].signature, at: .zero, pid: app.processIdentifier, bundleID: bundle).match == .exact(sequence ? "menu" : "open"))
    matcher.reset()
    #expect(matcher.decide(open.keys[0].signature, at: .zero, pid: app.processIdentifier, bundleID: "org.example.Other").match == .noMatch)

    var tap: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, context in tap = context; return context }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var deliveries: [String] = []
    func bind() {
      keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                       run: { id, _ in deliveries.append(id) }, runMatchedMenu: { id, target in
                         #expect(target == app)
                         deliveries.append(id)
                       })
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
    let browser = #"{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari","path":"/Applications/Safari.app"}"#
    let path = "https://example.invalid/a%2Fb?q=x+y#anchor"
    let command = #"{"openCommand":{"application":\#(browser),"path":"\#(path)","meta":{"id":"open","enabled":true,"name":"Example","notification":"capsule"}}}"#
    let fixture = row("web", #"{"key":"l","modifiers":["fn"]},{"key":"j"}"#, command: command)
    let source = #"[{"id":"config","name":"Example","groups":[{"id":"group","name":"Websites","workflows":[\#(fixture)]}]}]"#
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
    #expect(opened.count == 1 && opened.first?.path == path && opened.first?.application?.path == "/Applications/Safari.app")
    #expect(opened.first?.application?.bundleIdentifier == "com.apple.Safari" && opened.first?.meta.notification == .capsule)
    #expect(events == [.success("Example")])

    let missing = source.replacingOccurrences(of: "/Applications/Safari.app", with: "/absent/Example.app")
    for rejected in [missing, source.replacingOccurrences(of: "capsule", with: "unknown")] {
      try Data(rejected.utf8).write(to: url)
      let blocked = try await ConfigurationWriter.prepareLegacyImport(from: url)
      #expect(blocked.document.file?.hasImportedKeyboardRoutes == false)
    }
  }

  @Test(arguments: ["javascript:alert(1)", "shell://run", "/bin/sh", "/System/Library/CoreServices/Finder.app", "file:///bin/sh"])
  func `executable and custom destinations remain unbound`(path: String) async throws {
    let command = #"{"openCommand":{"path":"\#(path)","meta":{"id":"on","name":"On","enabled":true}}}"#
    let draft = try await imported([row("blocked", space, command: command, options: #""allowRepeat":false,"#)])
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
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
    #expect(try await runner.run("hide", origin: .keyboardTrigger(processIdentifier: front.processIdentifier)) == .succeeded)
    #expect(!ServiceRunner.hideOriginal(hide, running: [], frontmost: front))
  }

  @Test func `approved saved focus keeps scope, mode conflicts and physical event semantics`() async throws {
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let kinds: [Command.WindowFocus.Kind] = [.moveFocusToPreviousWindowFront, .moveFocusToNextWindowGlobal,
                                             .moveFocusToNextWindow, .moveFocusToNextWindowCenter,
                                             .moveFocusToNextWindowUpperLeftQuarter]
    let bindings = zip(kinds, ["g", "n", "s", "u", "c"]).map { kind, key in
      row(kind.rawValue, #"{"key":"\#(key)","modifiers":["fn"]}"#,
          command: #"{"windowFocusCommand":{"kind":"\#(kind.rawValue)","meta":{"id":"step","name":"Focus","enabled":true}}}"#)
    }
    let mode = #"{"id":"mode","name":"Test","isEnabled":true}"#
    let toggle = #"{"id":"toggle","name":"Toggle","commands":[{"builtInCommand":{"kind":{"userMode":{"action":"toggle","mode":\#(mode)}},"meta":{"id":"toggle","name":"Toggle","enabled":true}}}]}"#
    let blocked = bindings[0]
      .replacingOccurrences(of: #""id":"moveFocusToPreviousWindowFront""#, with: #""id":"blocked""#)
      .replacingOccurrences(of: #""key":"g""#, with: #""key":"x""#)
    let source = """
    [{"id":"c","name":"Config","userModes":[\(mode)],"groups":[
    {"id":"g","name":"Apps","rule":{"allowedBundleIdentifiers":["\(bundle)","org.example.Other"]},
     "workflows":[\(bindings.joined(separator: ",")),\(blocked)]},
    {"id":"m","name":"Conditional","userModes":[\(mode)],"workflows":[\(blocked.replacingOccurrences(of: "\"id\":\"blocked\"", with: "\"id\":\"conditional\""))]},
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
    let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, runOriginalWindowFocus: { selection, source in
      #expect(source == app)
      calls.append(selection)
      if case let .cycle(direction, scope) = selection {
        let rows = [(1, 10, 400), (4, 20, 400), (2, 20, 200), (3, 10, 400)].map { id, owner, width in
          WindowFocus.SpaceRing.Window(id: UInt32(id), owner: Int32(owner), frame: CGRect(x: 0, y: id, width: width, height: 300))
        }
        var ring = WindowFocus.StageRing()
        ring.observe(.init(windowID: 1, owner: 10), in: rows, scope: scope)
        guard let id = ring.select(direction) else { return false }

        return try Operation.RaiseVerifiedWindow.run(id: id, windows: { rows }, identity: { $0.id }, isCurrent: { true },
                                                     raise: { raised.append($0.id) }) == .raised
      }
      return true
    }, openEditor: { Issue.record("Unexpected editor launch") })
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
    let expected: [ServiceWindowCommands.SavedFocus] = [.cycle(.previous, .app), .cycle(.next, .space), .cycle(.next, .stage), .center, .quarter(.topLeft)]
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
      #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(key)","modifiers":["@"]}]}}},"meta":{"id":"\#(id)","name":"","delay":\#(delay),"enabled":true}}}"#
    }
    let commands = tap("first", "n", delay: 50) + "," + tap("second", "a", delay: 0)
    let binding = #"{"id":"serial","name":"Two steps","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"d"}],"allowRepeat":false}},"commands":[\#(commands)]}"#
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
    let signature = try #require(KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode).signature(for: .init(key: "d")))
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
    func rows(_ file: ConfigurationFile) -> [ConfigurationDocument.Workflow] { file.configurations.flatMap(\.groups).flatMap(\.workflows) }
    let old = rows(before), new = rows(after)
    #expect(old.map(\.id) == new.map(\.id))
    #expect(zip(old, new).allSatisfy { $0.trigger?.source == $1.trigger?.source })
    let beforeReview = before.activationReview(), afterReview = after.activationReview()
    #expect(beforeReview.workflowsRequiringInlineShellApproval.map(\.id) == afterReview.workflowsRequiringInlineShellApproval.map(\.id))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let baseline = Set(before.keyboardActivations().filter { $0.originalKey != nil }.map(\.workflowID))
      .union(before.approvedImportedKeyboardRoutes(layout: layout).keys)
    let routes = after.approvedImportedKeyboardRoutes(layout: layout)
    func recognized(_ workflow: ConfigurationDocument.Workflow) -> Bool {
      guard let trigger = workflow.trigger,
            let fields = (try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8))) as? [String: Any] else { return false }

      return fields["keyboardShortcuts"] != nil
    }
    let enabled = after.configurations.flatMap(\.groups).filter(\.isEnabled).flatMap(\.workflows).filter(\.isEnabled).filter(recognized)
    #expect(baseline.isSubset(of: Set(routes.keys)))
    #expect(Set(routes.keys) == Set(new.filter { $0.importedKeyboardRoute != nil }.map(\.id)))
    print("Keyboard import: rows=\(new.count) recognized=\(new.filter(recognized).count) enabledRecognized=\(enabled.count) originalBefore=\(baseline.count) migrated=\(routes.count) enabledBlocked=\(enabled.count - routes.count) newOriginalRoutes=\(Set(routes.keys).subtracting(baseline).count) sequences=\(routes.values.filter { $0.keys.count > 1 }.count)")
  }
}
