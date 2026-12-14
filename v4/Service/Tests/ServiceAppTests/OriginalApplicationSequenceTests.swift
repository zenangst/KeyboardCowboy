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
  @Test(arguments: [
    #"{"key":"Space","modifiers":["fn"]},{"key":","}"#,
    #"{"key":"⇥","modifiers":["^"]}"#,
  ])
  func `shared app open preserves its path and unavailable siblings`(prefix: String) async throws {
    let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
    let path = "/System/Library/CoreServices/Finder.app"
    let source = #"""
    [{"id":"c","name":"Test","groups":[{"id":"apps","name":"Apps","workflows":[
      {"id":"open","name":"Open","trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\#(prefix),{"key":"d"}]}},
       "commands":[{"applicationCommand":{"action":"open","modifiers":["switchSpace"],"application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"\#(path)"},"meta":{"id":"a","name":"Open","enabled":true}}}]},
      {"id":"blocked","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix),{"key":"z"}]}},"commands":[{"futureCommand":{}}]}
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
    #expect(matcher.receive(leaf.signature, at: .zero, frontmostBundleIdentifier: app.bundleIdentifier) == .exact("open"))
    var calls = 0
    let runner = ServiceRunner(frontmostApplication: { app }, recordAction: { action in
      guard case let .originalApplicationOpen(saved, _) = action else { Issue.record("Unexpected action"); return }
      #expect(saved.application.path == path && saved.modifiers == [.switchSpace])
      calls += 1
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    #expect(try await runner.run("open", origin: .keyboardTrigger(processIdentifier: app.processIdentifier)) == .succeeded)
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
      .init(workflowID: "editor-window", signature: root, allowedBundleIdentifiers: ["org.example.Editor"],
            continuation: [next], isAvailable: false),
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
      $0.bundleIdentifier != nil && $0.bundleIdentifier != finder.bundleIdentifier && $0.launchDate != nil && !$0.isTerminated
    })
    let appPath = "/System/Library/CoreServices/Finder.app"
    let modifiers: Set<Command.Application.Modifier> = switchSpace ? [.switchSpace, .waitForAppToLaunch] : [.waitForAppToLaunch]
    let archivedAction = switchSpace ? "peek" : "open"
    let workflowID = "saved-open"
    let source = """
    [{"id":"configuration","name":"Test","groups":[
      {"id":"scoped","name":"Scoped","rule":{"allowedBundleIdentifiers":["com.apple.finder"]},"workflows":[
        {"id":"\(workflowID)","name":"Saved open","execution":"serial",
          "commands":[{"applicationCommand":{"action":"\(archivedAction)",
            "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"\(appPath)"},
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
    guard case var .application(command) = row.content else { throw ConfigurationWriter.SaveError.unsupportedApplicationCommand }

    #expect(command.modifiers == [.waitForAppToLaunch])
    #expect((workflow.originalApplicationSequenceOpen == nil) == switchSpace)
    command.action = .open
    command.modifiers = modifiers
    if switchSpace {
      // Simulate the reviewed canonical v4 command while keeping the saved archive.
      workflow.commands[0] = .init(id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
                                   content: .application(command), legacyPayload: row.legacyPayload)
    }
    #expect(workflow.originalApplicationSequenceOpen == command)
    var changed = workflow
    var dropsOption = command
    dropsOption.modifiers.remove(.waitForAppToLaunch)
    changed.commands[0] = .init(id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
                                content: .application(dropsOption), legacyPayload: row.legacyPayload)
    #expect(changed.originalApplicationSequenceOpen == nil)
    file.configurations[0].groups[0].workflows[0] = workflow
    try file.importOriginalKeyboardTriggers(in: "scoped", layout: layout)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let localDraft = try ConfigurationReader.parse(JSONEncoder().encode(file))
    let doc = try await ConfigurationWriter.prepareActivationApproval(in: localDraft).document
    #expect(doc.file?.approvedImportedKeyboardRoutes(layout: layout)[workflowID]?.allowedBundles == ["com.apple.finder"])

    var front = finder
    var callback: MachPortSystem.EventTap.Context?
    var modifier = SystemFunctionInput()
    modifier.rule = tab ? .init() : nil
    let emit: SystemFunctionInput.Emit = { _, _, _, _ in }
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disruption,
            operations: .init(start: { _, _, context in callback = context; return context }, stop: { _, _, _ in }))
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
    keyboard.replace(from: doc, activeModeID: nil, pressPeek: { _, _ in Issue.record("Unexpected Peek"); return nil }, releasePeek: { _, _ in }, run: { id, pid in
      #expect(id == workflowID && pid == finder.processIdentifier)
      do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
      catch { Issue.record(error) }
    })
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
