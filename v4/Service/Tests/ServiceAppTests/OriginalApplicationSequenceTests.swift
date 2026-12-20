#if DEBUG
import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import Testing

@MainActor
struct OriginalApplicationSequenceTests {
  @Test(arguments: ["same", "changed", "repeat", "scope", "submit"])
  func `reopen and key requires the same focused window`(scenario: String) async throws {
    let app = try #require(NSWorkspace.shared.runningApplications.first { app in
      guard let id = app.bundleIdentifier, app.launchDate != nil, app.isFinishedLaunching,
            app.bundleURL?.pathExtension == "app", app.processIdentifier != getpid() else { return false }

      return NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1
    })
    let id = try #require(app.bundleIdentifier)
    let path = try #require(app.bundleURL?.path)
    let encoded = try String(decoding: JSONEncoder().encode(path), as: UTF8.self)
    let json = #"""
    [{"id":"c","name":"Test","groups":[{"id":"g","name":"Group",\#
    "rule":{"allowedBundleIdentifiers":["\#(scenario == "scope" ? "org.example.Other" : id)"]},"workflows":[
      {"id":"pair","name":"Reopen","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":\#
    \#(scenario == "repeat"),"shortcuts":[{"key":"1","modifiers":["~"]}]}},
       "commands":[{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"\#(id)",\#
    "bundleName":"Target","displayName":"Target","path":\#(encoded)},"meta":{"id":"open","name":"Open",\#
    "enabled":true}}},
       {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,\#
    "keyboardShortcuts":[{"key":"\#(scenario == "submit" ? "↩" : "1")","modifiers":["r$"]}]}}},"meta":{"id":"key",\#
    "name":"","enabled":true}}}]}
    ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    #expect(!file.hasImportedKeyboardRoutes)
    try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
    if !["same", "changed"].contains(scenario) {
      #expect(!file.hasImportedKeyboardRoutes)
      return
    }
    let doc = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    #expect(doc.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"]?.reopenPath == path)
    var calls: [String] = []
    let runner = ServiceRunner(
      frontmostApplication: { app },
      hasAccessibility: { true },
      canPost: { true },
      focusedButtonWindow: { target in
        .init(
          id: scenario == "changed" && !calls.isEmpty ? 2 : 1,
          pid: target.processIdentifier,
          launchDate: target.launchDate
        )
      },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app)
        calls.append(sequence.meta.id)
        return true
      }, launchForMenu: { command in
        calls.append(command.meta.id)
        return app
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    do {
      _ = try await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
        matchedApplication: app
      )
    } catch {
      #expect(scenario == "changed")
    }
    #expect(calls == (scenario == "changed" ? ["open"] : ["open", "key"]))
  }

  @Test(arguments: ["switchSpace", "waitForAppToLaunch"], ["fn", "^"])
  func `shared open then menu requires a serial handoff to the saved application`(
    modifier: String,
    prefix: String
  ) async throws {
    let apps = NSWorkspace.shared.runningApplications
      .filter { $0.launchDate != nil && $0.bundleURL?.pathExtension == "app" && $0.processIdentifier != getpid() }
    let target = try #require(apps.first { app in
      guard let id = app.bundleIdentifier else { return false }

      return NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1 && app.isFinishedLaunching
    })
    let source = try #require(apps.first { $0 != target })
    let id = try #require(target.bundleIdentifier)
    let path = try #require(target.bundleURL?.path)
    let encodedPath = try String(decoding: JSONEncoder().encode(path), as: UTF8.self)
    let json = #"""
    [{"id":"c","name":"Test","groups":[{"id":"apps","name":"Apps","workflows":[
      {"id":"pair","name":"Open and fill","execution":"serial",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["\#(prefix)"]},{"key":"y",\#
    "modifiers":["@"]}]}},
       "commands":[{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.disabled",\#
    "bundleName":"Other","displayName":"Other","path":"/Applications/Other.app"},"meta":{"id":"disabled",\#
    "name":"Other","enabled":false}}},
       {"applicationCommand":{"action":"open","modifiers":["\#(modifier)"],"application":{"bundleIdentifier":"\#(id)",\#
    "bundleName":"Target","displayName":"Target","path":\#(encodedPath)},"meta":{"id":"open","name":"Open",\#
    "enabled":true}}},
       {"menuBarCommand":{"meta":{"id":"pick","name":"Fill","enabled":true},"tokens":[{"menuItem":{"name":"Window"}},\#
    {"menuItem":{"name":"Fill"}}]}}]},
      {"id":"reserved","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a",\#
    "modifiers":["\#(prefix)"]},{"key":"z","modifiers":["fn"]}]}},"commands":[]}
    ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
    try file.importOriginalKeyboardTriggers(in: "apps", layout: layout)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let doc = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file))).document
    file = try #require(doc.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["pair"])
    #expect(route.claimsSharedPrefix == true && route.dispatchesRepeat == nil)
    let saved = file.configurations[0].groups[0].workflows[1].trigger
    file.configurations[0].groups[0].workflows[1].trigger = file.configurations[0].groups[0].workflows[0].trigger
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
    file.configurations[0].groups[0].workflows[1].trigger = saved
    file.configurations[0].groups[0].workflows[0].execution = "concurrent"
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["pair"] == nil)
    var front = source
    var calls: [String] = []
    @MainActor final class Launch {
      var override: (() -> NSRunningApplication)?
    }
    let launch = Launch()
    let runner = ServiceRunner(
      frontmostApplication: { front },
      hasAccessibility: { true },
      pickOriginalMenuBar: { menu, app in
        #expect(app == target && menu.meta.id == "pick")
        calls.append("pick")
        return true
      }, launchForMenu: { command in
        #expect(command.modifiers == (modifier == "switchSpace" ? [.switchSpace] : [.waitForAppToLaunch]))
        calls.append("open")
        front = target
        return launch.override?() ?? target
      },
      openEditor: { Issue.record("Unexpected editor") }
    )
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    var callback: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disruption,
        operations: .init(start: { _, _, context in callback = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { front }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    var finished = false
    keyboard.replace(
      from: doc,
      activeModeID: nil,
      pressPeek: { _, _ in nil },
      releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Missing captured app") },
      runMatchedMenu: { workflow, app in
        #expect(app == source)
        do { #expect(try await runner.run(
          workflow,
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          matchedApplication: app
        ) == .succeeded) }
        catch { Issue.record(error) }
        finished = true
      }
    )
    let tap = try #require(callback)
    for key in route.keys {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = CGEventFlags(rawValue: key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      #expect(tap.deliver(type: .keyDown, event: event) == nil)
      event.type = .keyUp
      _ = tap.deliver(type: .keyUp, event: event)
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while !finished, ContinuousClock.now < deadline { await Task.yield() }
    #expect(finished)
    #expect(calls == ["open", "pick"])
    launch.override = { source }
    front = source
    _ = try? await runner.run(
      "pair",
      origin: .keyboardTrigger(processIdentifier: source.processIdentifier),
      matchedApplication: source
    )
    #expect(calls == ["open", "pick", "open"])
    launch.override = { front = .current; return target }
    front = source
    _ = try? await runner.run(
      "pair",
      origin: .keyboardTrigger(processIdentifier: source.processIdentifier),
      matchedApplication: source
    )
    #expect(calls == ["open", "pick", "open", "open"])
    front = source
    launch.override = { [weak runner] in runner?.setWorkflowsEnabled(false); return target }
    _ = try? await runner.run(
      "pair",
      origin: .keyboardTrigger(processIdentifier: source.processIdentifier),
      matchedApplication: source
    )
    #expect(calls == ["open", "pick", "open", "open", "open"])
  }

  @Test(arguments: [
    #"{"key":"Space","modifiers":["fn"]},{"key":","}"#,
    #"{"key":"⇥","modifiers":["^"]}"#,
  ])
  func `shared app open preserves its path and unavailable siblings`(prefix: String) async throws {
    let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
    let path = "/System/Library/CoreServices/Finder.app"
    let source = #"""
    [{"id":"c","name":"Test","groups":[{"id":"apps","name":"Apps","workflows":[
      {"id":"open","name":"Open","trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\#(prefix),\#
    {"key":"d"}]}},
       "commands":[{"applicationCommand":{"action":"open","modifiers":["switchSpace"],\#
    "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
    "path":"\#(path)"},"meta":{"id":"a","name":"Open","enabled":true}}}]},
      {"id":"blocked","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix),{"key":"z"}]}},\#
    "commands":[{"futureCommand":{}}]}
    ]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    var file = try #require(draft.file)
    try file.importOriginalKeyboardTriggers(in: "apps", layout: layout)
    let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let doc = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    var rules: [KeyboardTriggers.Rule] = []
    let routes = try #require(doc.file).approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
    let route = try #require(routes["open"])
    #expect(route.claimsSharedPrefix == true && route.retainWhileModifierHeld != true)
    #expect(rules.contains { $0.workflowID == "blocked" && !$0.isAvailable })
    var matcher = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
    for key in route.keys.dropLast() {
      #expect(matcher.receive(key.signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .partial)
    }
    let leaf = try #require(route.keys.last)
    #expect(matcher
      .receive(leaf.signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .exact("open"))
    var calls = 0
    let runner = ServiceRunner(frontmostApplication: { app }, recordAction: { action in
      guard case let .originalApplicationOpen(saved, _) = action else { Issue.record("Unexpected action"); return }

      #expect(saved.application.path == path && saved.modifiers == [.switchSpace])
      calls += 1
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    #expect(try await runner
      .run("open", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
    #expect(calls == 1)
  }

  @Test func `retained application prefix still respects the new app's unavailable leaf`() {
    let fn = CGEventFlags.maskSecondaryFn.rawValue
    let root = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_A), flags: fn)
    let first = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_C), flags: fn)
    let next = KeyboardTriggers.Signature(keyCode: UInt16(kVK_ANSI_X), flags: fn)
    var matcher = KeyboardActivation.MatchingSession(rules: [
      .init(workflowID: "calendar-open", signature: root, continuation: [first], retainWhileModifierHeld: true),
      .init(workflowID: "editor-open", signature: root, continuation: [next], retainWhileModifierHeld: true),
      .init(
        workflowID: "editor-window",
        signature: root,
        allowedBundleIdentifiers: ["org.example.Editor"],
        continuation: [next],
        isAvailable: false
      ),
      .init(workflowID: "standalone-close", signature: next),
    ])
    #expect(matcher.decide(root, at: .zero, pid: 1, bundleID: "org.example.Other").match == .partial)
    #expect(matcher.decide(first, at: .zero, pid: 1, bundleID: "org.example.Other").match == .exact("calendar-open"))
    #expect(matcher.retainsAcrossFocus)
    let unavailable = matcher.decide(next, at: .zero, pid: 2, bundleID: "org.example.Editor")
    #expect(unavailable.match == .unavailable && unavailable.disposition == .suppress)
    #expect(matcher.pendingChordCount == 0)
    #expect(matcher.decide(next, at: .zero, pid: 2, bundleID: "org.example.Editor").match == .exact("standalone-close"))
    #expect(matcher.decide(root, at: .zero, pid: 1, bundleID: "org.example.Other").match == .partial)
    #expect(matcher.decide(first, at: .zero, pid: 1, bundleID: "org.example.Other").match == .exact("calendar-open"))
    #expect(matcher.decide(next, at: .zero, pid: 3, bundleID: "org.example.New").match == .exact("editor-open"))
    matcher.modifiersChanged(flags: 0)
    #expect(matcher.pendingChordCount == 0)
  }

  @Test(arguments: [false, true], [false, true])
  func `scoped Fn sequence dispatches the exact saved app and modifiers`(tab: Bool, switchSpace: Bool) async throws {
    let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
    let other = try #require(NSWorkspace.shared.runningApplications.first {
      $0.bundleIdentifier != nil && $0.bundleIdentifier != finder.bundleIdentifier && $0.launchDate != nil && !$0
        .isTerminated
    })
    let appPath = "/System/Library/CoreServices/Finder.app"
    let modifiers: Set<Command.Application.Modifier> = switchSpace ? [.switchSpace, .waitForAppToLaunch] :
      [.waitForAppToLaunch]
    let archivedAction = switchSpace ? "peek" : "open"
    let workflowID = "saved-open"
    let source = """
    [{"id":"configuration","name":"Test","groups":[
      {"id":"scoped","name":"Scoped","rule":{"allowedBundleIdentifiers":["com.apple.finder"]},"workflows":[
        {"id":"\(workflowID)","name":"Saved open","execution":"serial",
          "commands":[{"applicationCommand":{"action":"\(archivedAction)",
            "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\
    "path":"\(appPath)"},
            "meta":{"id":"app","name":"Saved app","enabled":true},"modifiers":["waitForAppToLaunch","addToStage"]}}],
          "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"p"}]}}}
      ]}
    ]}]
    """
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(draft.file)
    var workflow = file.configurations[0].groups[0].workflows[0]
    let row = try #require(workflow.commands.first)
    guard case var .application(command) = row.content
    else { throw ConfigurationWriter.SaveError.unsupportedApplicationCommand }

    #expect(command.modifiers == [.waitForAppToLaunch])
    #expect((workflow.originalApplicationSequenceOpen == nil) == switchSpace)
    command.action = .open
    command.modifiers = modifiers
    if switchSpace {
      // Simulate the reviewed canonical v4 command while keeping the saved archive.
      workflow.commands[0] = .init(
        id: row.id,
        name: row.name,
        isEnabled: row.isEnabled,
        kind: row.kind,
        content: .application(command),
        legacyPayload: row.legacyPayload
      )
    }
    #expect(workflow.originalApplicationSequenceOpen == command)
    var changed = workflow
    var dropsOption = command
    dropsOption.modifiers.remove(.waitForAppToLaunch)
    changed.commands[0] = .init(
      id: row.id,
      name: row.name,
      isEnabled: row.isEnabled,
      kind: row.kind,
      content: .application(dropsOption),
      legacyPayload: row.legacyPayload
    )
    #expect(changed.originalApplicationSequenceOpen == nil)
    file.configurations[0].groups[0].workflows[0] = workflow
    try file.importOriginalKeyboardTriggers(in: "scoped", layout: layout)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let localDraft = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let doc = try await ConfigurationWriter.prepareActivationApproval(in: localDraft).document
    #expect(doc.file?.approvedImportedKeyboardRoutes(layout: layout)[workflowID]?
      .allowedBundles == ["com.apple.finder"])

    var front = finder
    var callback: MachPortSystem.EventTap.Context?
    var modifier = SystemFunctionInput()
    modifier.rule = tab ? .init() : nil
    let emit: SystemFunctionInput.Emit = { _, _, _, _ in }
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
      .init(
        syntheticSignature: signature,
        handler: handler,
        onDisruption: disruption,
        operations: .init(start: { _, _, context in callback = context; return context }, stop: { _, _, _ in })
      )
    }, frontmost: { front }, canPost: { true }, hasAccess: { true }, secureInput: { false }, postReplay: { _, _ in
      Issue.record("Unexpected replay")
    })
    try keyboard.startRemapping(remap: { event in
      do { return try modifier.route(event, eligible: true, emit: emit) ?? true }
      catch { Issue.record(error); return false }
    }, forwardsContinuation: { modifier.forwardingContinuation }, finishMatch: { event, forwards in
      do { return try modifier.finishMatch(event, forwards: forwards, emit: emit) }
      catch { Issue.record(error); return false }
    }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }

    let expected = command
    var actions = 0
    let runner = ServiceRunner(frontmostApplication: { front }, recordAction: { action in
      guard case let .originalApplicationOpen(saved, false) = action else { Issue.record("Wrong step"); return }

      #expect(saved == expected && saved.application.path == appPath)
      actions += 1
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    keyboard.replace(
      from: doc,
      activeModeID: nil,
      pressPeek: { _, _ in Issue.record("Unexpected Peek"); return nil },
      releasePeek: { _, _ in },
      run: { id, pid in
        #expect(id == workflowID && pid == finder.processIdentifier)
        do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
        catch { Issue.record(error) }
      }
    )
    let tap = try #require(callback)
    func passes(_ code: Int, _ type: CGEventType, fn: Bool = false) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
      event.flags = fn ? [.maskNonCoalesced, .maskSecondaryFn] : .maskNonCoalesced
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(front.processIdentifier))
      return tap.deliver(type: type, event: event) === event
    }
    let root = try #require(layout.keyCode(for: "a"))
    let leaf = try #require(layout.keyCode(for: "p"))
    for target in [other, finder] {
      front = target
      if tab { #expect(try !passes(kVK_Tab, .keyDown)) }
      #expect(try passes(root, .keyDown, fn: !tab) == (target == other))
      _ = try passes(root, .keyUp, fn: !tab)
      if tab { #expect(try passes(kVK_Tab, .keyUp)) }
      #expect(try passes(leaf, .keyDown) == (target == other))
      #expect(try passes(leaf, .keyUp))
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while actions < 1, ContinuousClock.now < deadline { await Task.yield() }
    #expect(actions == 1)
  }
}
#endif
