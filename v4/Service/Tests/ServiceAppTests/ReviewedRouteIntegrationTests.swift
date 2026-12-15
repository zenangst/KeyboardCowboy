#if DEBUG
import AppKit
@testable import Configuration
import KeyCodeSystem
@testable import MachPortSystem
import os
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ReviewedRouteIntegrationTests {
  @Test(arguments: ["success", "invalid count", "copy failed", "revoked", "focus lost"])
  func `selection handoff requires one exact keyboard review and successful copy`(scenario: String) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }
    let app = try #require(NSWorkspace.shared.frontmostApplication)
    let bundle = try #require(app.bundleIdentifier)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Sites","rule":{"allowedBundleIdentifiers":["\#(bundle)","org.example.Site"]},
    "workflows":[{"id":"w","name":"Selection","execution":"serial","commands":[
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"/fixture/tool count"}},"meta":{"id":"start","enabled":true,"name":"Count","variableName":"BEFORE"}}},
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"c","modifiers":["@"]}]}}},"meta":{"id":"copy","name":"Copy","enabled":true,"delay":10}}},
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"/fixture/tool $BEFORE"}},"meta":{"id":"finish","enabled":true,"name":"Finish"}}}],
    "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"g","modifiers":["r@"]}]}}}]}]}]
    """#
    let legacy = home.appending(path: "legacy.json")
    try Data(source.utf8).write(to: legacy)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let document = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    try document.source.write(to: location.url)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    let review = try #require(InlineShellApproval.keyboardReview(in: document, at: location, workflow: address, commandID: "start"))
    #expect(review.copyHandoff?.finalSource == "/fixture/tool $BEFORE")
    #expect(review.binding?.allowedBundles.count == 2)
    #expect(InlineShellApproval.keyboardReview(in: document, at: location, workflow: address, commandID: "finish") == nil)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: location).isEmpty)
    try InlineShellApproval.approve(review, at: location)
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    let calls = OSAllocatedUnfairLock(initialState: [String]())
    var current: NSRunningApplication? = app
    let runner = ServiceRunner(frontmostApplication: { current }, hasAccessibility: { true }, canPost: { true }, makeScriptDispatcher: {
      ServiceInlineShellTests.shellDispatcher { _ in
        Issue.record("Unexpected shell interpolation")
        return nil
      } reviewedShellFile: { args in
        #expect(args.first == "/fixture/tool" && args.count == 2)
        calls.withLock { $0.append(args.last ?? "") }
        return scenario == "invalid count" ? "42;false" : "42"
      }
    }, postKeyboardSequence: { sequence, _, target in
      #expect(target == app && sequence.layoutPlayback?.keys.first?.label == "c")
      calls.withLock { $0.append("copy") }
      if scenario == "revoked" { try InlineShellApproval.revoke(review, at: location) }
      if scenario == "focus lost" { current = nil }
      return scenario != "copy failed"
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let result = try? await runner.run("w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier), keyboardShell: (location, receipt))
    #expect((result == .succeeded) == (scenario == "success"))
    let recorded = calls.withLock { $0 }
    #expect(recorded == (scenario == "success" ? ["count", "copy", "42"] : scenario == "invalid count" ? ["count"] : ["count", "copy"]))
    if scenario == "success" {
      var file = try #require(document.file)
      file.configurations[0].groups[0].workflows[0].commands[2].inlineShellRevision = UUID()
      let edited = try ConfigurationReader.parse(JSONEncoder().encode(file))
      try edited.source.write(to: location.url)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location).isEmpty)
    }
  }

  @Test func `shell bindings survive metadata updates but not writes or replacements`() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let files = ["workflows.json", "approvals.json"].map { home.appending(path: $0) }
    for file in files { try Data("{}".utf8).write(to: file) }
    let revision = try #require(ShellBindingRevision(files: files))
    try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: files[0].path)
    #expect(revision.isCurrent)
    try Data("[]".utf8).write(to: files[0])
    #expect(!revision.isCurrent)
    let refreshed = try #require(ShellBindingRevision(files: files))
    try Data("[]".utf8).write(to: files[1], options: .atomic)
    #expect(!refreshed.isCurrent)
  }

  @Test func `keyboard shell requires exact current independent consent before consuming`() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }
    let app = try #require(NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && $0.bundleIdentifier != nil })
    let bundle = try #require(app.bundleIdentifier)
    let otherApp = try #require(NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && $0.bundleIdentifier != bundle })
    let otherBundle = try #require(otherApp.bundleIdentifier)
    let legacy = home.appending(path: "legacy.json")
    func shell(_ id: String, key: String, modifiers: String = #""fn""#) -> String {
      let source = ["move", "resize", "second", "pair"].contains(id) ? "/fixture/tool --direction west" : #"  fixture only\n"#
      return #"""
      {"id":"\#(id)","name":"Workflow","execution":"serial","commands":[{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"\#(source)"}},"meta":{"id":"s","enabled":true,"name":"Shell"}}}],
       "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"\#(key)","modifiers":[\#(modifiers)]}]}}}
      """#
    }
    let rows = [shell("w", key: "x"), shell("second", key: "x", modifiers: #""@","fn""#)].joined(separator: ",")
    let globalRow = shell("global", key: "x")
    let denyRow = shell("fallback", key: "u")
    let olderGlobal = shell("older", key: "x")
    let pair = shell("pair", key: "q").replacingOccurrences(of: #""shortcuts":["#, with: #""shortcuts":[{"key":"l","modifiers":["fn"]},"#)
    let sibling = shell("sibling", key: "x").replacingOccurrences(of: #""shortcuts":["#, with: #""shortcuts":[{"key":"l","modifiers":["fn"]},"#)
    let triple = shell("triple", key: "j").replacingOccurrences(of: #"{"key":"j","modifiers":["fn"]}"#, with: #"{"key":"Space","modifiers":["fn"]},{"key":","},{"key":"j"}"#)
    let bytes = #"""
    [{"id":"c","name":"Fixture","groups":[
      {"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)","example.additional"]},"workflows":[\#(rows)]},
      {"id":"global","name":"Global","workflows":[\#(olderGlobal),\#(globalRow),\#(pair),\#(sibling),
       \#(shell("move", key: "h", modifiers: #""^","fn""#)),\#(shell("resize", key: "h", modifiers: #""~","fn""#)),\#(triple),
       {"id":"folder","name":"Folder","commands":[{"openCommand":{"path":"\#(home.path)","meta":{"id":"open","name":"Folder","enabled":true}}}],
        "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"f"},{"key":"a"}]}}},
       {"id":"incoming","name":"Incoming","commands":[],"trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"l","modifiers":["fn"]}]}}},
       {"id":"sequence","name":"Sequence","commands":[],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"x","modifiers":["fn"]}]}}}]},
      {"id":"timed","name":"Scoped prefix","rule":{"allowedBundleIdentifiers":["\#(otherBundle)"]},"workflows":[
        {"id":"timed-pair","name":"Reserved","commands":[],"trigger":{"keyboardShortcuts":{"holdDuration":0.1,"allowRepeat":false,"shortcuts":[{"key":"a","modifiers":["fn"]},{"key":"x","modifiers":["fn"]}]}}}]},
      {"id":"deny","name":"Fallback","rule":{"disallowedBundleIdentifiers":["\#(bundle)","example.additional"]},"workflows":[\#(denyRow)]}
    ]}]
    """#
    try Data(bytes.utf8).write(to: legacy)
    let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let imported = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try await ConfigurationWriter.prepareEdit(in: imported) {
      try $0.importOriginalKeyboardTriggers(in: "global", layout: layout)
    }.document
    let before = try #require(imported.file)
    let after = try #require(pending.file)
    let groups = await after.newlyAvailableKeyboardGroups(since: before, layout: layout)
    #expect(groups.scripts == ["Global"])
    #expect(await after.newlyAvailableKeyboardGroups(since: after, layout: layout).scripts.isEmpty)
    #expect(after.requiresActivationReview)
    #expect(!FileManager.default.fileExists(atPath: InlineShellApproval.keyboardApprovalURL(at: location).path))
    let document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try document.source.write(to: location.url, options: .atomic)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    let manual = try #require(InlineShellApproval.review(in: document, at: location, workflow: address, commandID: "s"))
    let review = try #require(InlineShellApproval.keyboardReview(in: document, at: location, workflow: address, commandID: "s"))
    let key = try #require(review.binding?.keys.first)
    let globalAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "global", workflowID: "global")
    let globalReview = try #require(InlineShellApproval.keyboardReview(in: document, at: location, workflow: globalAddress, commandID: "s"))
    #expect(Set(globalReview.binding?.excludedBundleIdentifiers ?? []) == [bundle, "example.additional"])
    #expect(Set(review.binding?.allowedBundles ?? []) == [bundle, "example.additional"])
    let otherAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "second")
    let otherReview = try #require(InlineShellApproval.keyboardReview(in: document, at: location, workflow: otherAddress, commandID: "s"))
    let commandFlags = try #require(otherReview.binding?.keys.first?.flags)
    var conflict = try #require(document.file)
    conflict.configurations[0].groups[0].workflows[1].keyboardActivation = .init(keyCode: key.code, modifiers: [.function])
    let blocked = try ConfigurationReader.parse(JSONEncoder().encode(conflict))
    #expect(InlineShellApproval.keyboardReview(in: blocked, at: location, workflow: address, commandID: "s") == nil)
    var dispatches = 0
    @MainActor final class Input {
      var foreground: NSRunningApplication?
      var addedFlags: CGEventFlags = []
    }
    let input = Input()
    input.foreground = app
    let runner = ServiceRunner(frontmostApplication: { input.foreground }, makeScriptDispatcher: {
      dispatches += 1
      return ServiceInlineShellTests.shellDispatcher { source in
        #expect(source.utf8.elementsEqual("  fixture only\n".utf8))
        return nil
      } legacyDirect: { source in
        #expect(source == "/fixture/tool --direction west")
        return nil
      }
    }, openEditor: { Issue.record("Unexpected editor") })
    runner.loadConfiguration(document)
    defer { runner.stop() }
    var context: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }))
    }, frontmost: { input.foreground }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { event in
      event.event.flags.formUnion(input.addedFlags)
      return true
    }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let tap = try #require(context)
    func press(
      code: UInt16? = nil, flags: UInt64? = nil, pid: Int64 = 0, repeatOnly: Bool = false, held: Bool = false, ownsUp: Bool = false,
    ) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code ?? key.code, keyDown: true))
      event.flags = .init(rawValue: flags ?? key.flags)
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatOnly ? 1 : 0)
      let consumed = tap.deliver(type: .keyDown, event: event) == nil
      if held {
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      }
      event.type = .keyUp
      #expect((tap.deliver(type: .keyUp, event: event) == nil) == ownsUp)
      return consumed
    }
    var completed: [String] = []
    var canRun = true
    func bind(_ snapshot: ConfigurationDocument? = nil) {
      let saved = snapshot ?? document
      runner.loadConfiguration(saved)
      keyboard.replace(from: saved, activeModeID: nil, shellLocation: location, canRunShell: { canRun }, runShell: { id, pid, token in
        do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid), keyboardShell: (location, token)) == .succeeded) }
        catch { Issue.record(error) }
        completed.append(id)
      }, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: { _, _ in Issue.record("Unexpected ordinary dispatch") })
    }
    try InlineShellApproval.approve(manual, at: location)
    bind()
    #expect(try !press())
    try InlineShellApproval.revoke(manual, at: location)
    // A previously unguardable scoped sequence excluded the entire app from the grant.
    var restricted = try #require(document.file)
    let timed = try #require(restricted.configurations[0].groups[2].workflows[0].trigger)
    restricted.configurations[0].groups[2].workflows[0].trigger = .init(timed.source.replacingOccurrences(of: "holdDuration", with: "unknownTiming"))
    let prior = try ConfigurationReader.parse(JSONEncoder().encode(restricted))
    try prior.source.write(to: location.url, options: .atomic)
    let narrow = try #require(InlineShellApproval.keyboardReview(in: prior, at: location, workflow: globalAddress, commandID: "s"))
    #expect(narrow.binding?.matchesScope(otherBundle) == false)
    try InlineShellApproval.approve(narrow, at: location)
    try document.source.write(to: location.url, options: .atomic)
    let retained = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["global"])
    #expect(retained.binding == narrow.binding)
    #expect(InlineShellApproval.approvedSource(for: globalReview, at: location) == nil)
    try InlineShellApproval.approve(globalReview, at: location)
    bind()
    #expect(try !press())
    #expect(try !press(flags: commandFlags))
    try InlineShellApproval.approve(review, at: location)
    try InlineShellApproval.approve(otherReview, at: location)
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    bind()
    input.foreground = otherApp
    let prefix = try #require(layout.keyCode(for: "a").flatMap(UInt16.init(exactly:)))
    #expect(try !press(code: prefix))
    #expect(try !press())
    input.addedFlags = .maskSecondaryFn
    #expect(try !press(code: prefix, flags: CGEventFlags.maskNonCoalesced.rawValue))
    input.addedFlags = []
    #expect(try !press())
    canRun = false
    #expect(try !press())
    canRun = true
    try #require(try press(held: true))
    let globalDeadline = ContinuousClock.now + .seconds(2)
    while completed.isEmpty, ContinuousClock.now < globalDeadline { await Task.yield() }
    #expect(completed == ["global"])
    input.foreground = app
    let globalReceipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["global"])
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("global", origin: .keyboardTrigger(processIdentifier: app.processIdentifier), keyboardShell: (location, globalReceipt))
    }
    #expect(try !press(pid: 123))
    #expect(try !press(repeatOnly: true))
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) { try await runner.run("w", cliLocation: location) }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("w", keyboardShell: (location, review)) }
    try #require(try press())
    let deadline = ContinuousClock.now + .seconds(2)
    while completed.count < 2, ContinuousClock.now < deadline { await Task.yield() }
    #expect(completed == ["global", "w"] && dispatches == 2)
    input.addedFlags = .maskSecondaryFn
    try #require(try press(flags: commandFlags & ~CGEventFlags.maskSecondaryFn.rawValue))
    input.addedFlags = []
    let commandDeadline = ContinuousClock.now + .seconds(2)
    while completed.count < 3, ContinuousClock.now < commandDeadline { await Task.yield() }
    #expect(completed == ["global", "w", "second"] && dispatches == 3)
    try InlineShellApproval.revoke(review, at: location)
    #expect(Set(InlineShellApproval.approvedKeyboardReviews(in: document, at: location).keys) == ["global", "second"])
    #expect(try !press())
    await #expect(throws: ServiceIPC.Failure.inlineShellApprovalRequired) {
      try await runner.run("w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier), keyboardShell: (location, receipt))
    }
    try InlineShellApproval.approve(review, at: location)
    #expect(InlineShellApproval.approvedSource(for: receipt, at: location) == nil)
    bind()
    let pairAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "global", workflowID: "pair")
    let pairReview = try #require(InlineShellApproval.keyboardReview(in: document, at: location, workflow: pairAddress, commandID: "s"))
    let path = try #require(pairReview.binding?.keys)
    try #require(path.count == 2)
    let root = path[0].code, leaf = path[1].code
    #expect(try !press(code: root))
    #expect(try !press(code: leaf))
    try InlineShellApproval.approve(pairReview, at: location)
    bind()
    #expect(try !press(code: prefix))
    #expect(try !press(code: root))
    #expect(try !press(code: leaf))
    #expect(try press(code: root, ownsUp: true))
    #expect(try !press(code: leaf, pid: 42))
    #expect(try !press(code: leaf))
    #expect(try press(code: root, ownsUp: true))
    #expect(try press(ownsUp: true))
    #expect(try press(code: root, ownsUp: true))
    #expect(completed.count == 3 && dispatches == 3)
    #expect(try press(code: leaf, ownsUp: true))
    let pairDeadline = ContinuousClock.now + .seconds(2)
    while completed.count < 4, ContinuousClock.now < pairDeadline { await Task.yield() }
    #expect(completed == ["global", "w", "second", "pair"] && dispatches == 4)
    #expect(try press(code: root, ownsUp: true))
    try InlineShellApproval.revoke(pairReview, at: location)
    #expect(try !press(code: leaf))
    for id in ["move", "resize", "triple"] {
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "global", workflowID: id)
      let token = try #require(InlineShellApproval.keyboardReview(in: document, at: location, workflow: address, commandID: "s"))
      let keys = try #require(token.binding?.keys)
      try InlineShellApproval.approve(token, at: location)
      bind()
      if keys.count == 3 {
        #expect(try press(code: keys[0].code, flags: keys[0].flags, ownsUp: true))
        #expect(try press(code: keys[1].code, flags: keys[1].flags, ownsUp: true))
        try InlineShellApproval.revoke(token, at: location)
        #expect(try press(code: keys[2].code, flags: keys[2].flags, ownsUp: true))
        #expect(dispatches == 6)
        try InlineShellApproval.approve(token, at: location)
        bind()
      }
      input.addedFlags = .maskSecondaryFn
      if id == "move" { input.addedFlags = try #require(ModifierRemapInput.control.replacingPressedState(in: .maskSecondaryFn, with: true)) }
      let physical = keys[0].flags & ~input.addedFlags.rawValue
      #expect(try !press(code: keys[0].code, flags: physical, pid: 42))
      let before = completed.count
      #expect(try press(code: keys[0].code, flags: physical, ownsUp: keys.count > 1))
      input.addedFlags = []
      for stroke in keys.dropFirst() {
        #expect(completed.count == before)
        #expect(try press(code: stroke.code, flags: stroke.flags, ownsUp: true))
      }
      let limit = ContinuousClock.now + .seconds(2)
      while completed.count == before, ContinuousClock.now < limit { await Task.yield() }
      #expect(completed.last == id && dispatches == before + 1)
    }
    input.addedFlags = CGEventFlags(rawValue: commandFlags)
    #expect(try !press())
    input.addedFlags = .maskSecondaryFn
    for _ in 0 ..< 3 {
      #expect(try press(flags: commandFlags & ~CGEventFlags.maskSecondaryFn.rawValue))
    }
    let burstDeadline = ContinuousClock.now + .seconds(1)
    while completed.count < 10, ContinuousClock.now < burstDeadline { await Task.yield() }
    #expect(completed.count == 10 && completed.suffix(3) == ["second", "second", "second"])
    input.addedFlags = []
    bind()
    var disabled = try #require(document.file)
    disabled.configurations[0].groups[0].workflows[0].isEnabled = false
    let disabledBytes = try JSONEncoder().encode(disabled)
    try disabledBytes.write(to: location.url, options: .atomic)
    #expect(try !press())
    let disabledDocument = try ConfigurationReader.parse(disabledBytes)
    #expect(InlineShellApproval.keyboardReview(in: disabledDocument, at: location, workflow: address, commandID: "s") == nil)
    let surviving = InlineShellApproval.approvedKeyboardReviews(in: disabledDocument, at: location)
    #expect(surviving["w"] == nil && surviving["second"] != nil)
    bind(disabledDocument)
    #expect(try !press())
    #expect(dispatches == 10)
  }

  @Test(arguments: ["q", "u"])
  func `scoped import`(key: String) async throws {
    let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
    var app = try #require(apps.first)
    let other = try #require(apps.first { $0.bundleIdentifier != app.bundleIdentifier })
    let open = #"{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"open","enabled":true,"name":"Open"}}}"#
    let shell = #"{"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"printf example"}},"meta":{"id":"script","name":"Script","enabled":true}}}"#
    let button = #"{"uiElementCommand":{"predicates":[{"id":"p","kind":"button","compare":{"equals":{}},"properties":["identifier"],"value":"fixture-button"}],"meta":{"id":"press","name":"Press","enabled":true}}}"#
    func menu(_ root: String, _ item: String) -> String {
      #"{"menuBarCommand":{"meta":{"id":"menu","name":"Menu","enabled":true},"tokens":[{"menuItem":{"name":"\#(root)"}},{"menuItem":{"name":"\#(item)"}}]}}"#
    }
    let text = #"{"textCommand":{"kind":{"insertText":{"_0":{"input":"fixture","mode":"Instant","actions":[],"meta":{"id":"t","name":"Text","enabled":true}}}}}}"#
    let playback = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"},{"key":"-","modifiers":["$"]}]}}},"meta":{"id":"keys","enabled":true,"name":"Play"}}}"#
    let singleOutput = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"g"}]}}},"meta":{"id":"keys","enabled":true,"name":"Tap"}}}"#
    func group(_ id: String, bundle: String, key: String, command: String, allowRepeat: Bool? = false) -> String {
      let repeatField = allowRepeat.map { #""allowRepeat":\#($0),"# } ?? ""
      return #"{"id":"group-\#(id)","name":"Group","rule":{"allowedBundleIdentifiers":["\#(bundle)"]},"workflows":[{"id":"\#(id)","name":"Example","commands":[\#(command)],"trigger":{"keyboardShortcuts":{\#(repeatField)"shortcuts":[{"key":"\#(key)","modifiers":["fn"]}]}}}]}"#
    }
    let firstBundle = try #require(app.bundleIdentifier)
    let groups = try [
      group("first", bundle: firstBundle, key: key, command: open),
      group("second", bundle: #require(other.bundleIdentifier), key: key, command: open),
      group("shell", bundle: firstBundle, key: "b", command: shell),
      group("button", bundle: firstBundle, key: "v", command: button),
      group("text", bundle: firstBundle, key: "t", command: text),
      group("pairs", bundle: firstBundle, key: "p", command: playback),
      group("edges", bundle: firstBundle, key: "e", command: playback, allowRepeat: nil),
      group("unreviewed-tap", bundle: firstBundle, key: "a", command: singleOutput + "," + menu("File", "Example").replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false"#)),
    ]
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let source = #"[{"id":"c","name":"Example","groups":[\#(groups.joined(separator: ","))]}]"#
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    var reviewDraft = try #require(pending.file)
    let unreviewed = try #require(reviewDraft.configurations[0].groups.firstIndex { $0.id == "group-unreviewed-tap" })
    // Approving the file must not activate a tap omitted from the reviewed routes.
    reviewDraft.configurations[0].groups[unreviewed].workflows[0].importedKeyboardRoute = nil
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(reviewDraft))).document
    let review = try #require(approved.file).activationReview()
    #expect(review.runnableWorkflows.contains { $0.id == "button" })
    #expect(review.legacyTriggerWorkflows.contains { $0.id == "button" })
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var context: MachPortSystem.EventTap.Context?
    let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
      .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
            operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }))
    }, frontmost: { app }, canPost: { true }, hasAccess: { true }, secureInput: { false })
    try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let tap = try #require(context)
    var callbacks: [String] = []
    var actions: [String] = []
    let runner = ServiceRunner(frontmostApplication: { app }, recordAction: { action in
      if case let .originalApplication(_, bundle) = action { actions.append(bundle) }
      else { Issue.record("Unexpected action") }
    }, openEditor: { Issue.record("Unexpected editor") })
    defer { runner.stop() }
    func bind(_ document: ConfigurationDocument) {
      runner.loadConfiguration(document)
      keyboard.replace(from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: { id, pid in
        do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
        catch { Issue.record(error) }
        callbacks.append(id)
      })
    }
    func press(_ label: String, expectRepeatPassthrough: Bool = false) throws -> Bool {
      let code = try #require(layout.keyCode(for: label))
      let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: true))
      down.flags = [.maskNonCoalesced, .maskSecondaryFn]
      down.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      let consumed = tap.deliver(type: .keyDown, event: down) == nil
      if expectRepeatPassthrough {
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: down) != nil)
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
      }
      down.type = .keyUp
      let release = tap.deliver(type: .keyUp, event: down)
      if expectRepeatPassthrough { #expect(release != nil) }
      return consumed
    }
    bind(pending)
    #expect(try !press(key))
    bind(approved)
    #expect(try !press("b"))
    #expect(try !press("v"))
    #expect(try !press("t"))
    #expect(try !press("p", expectRepeatPassthrough: true))
    #expect(try !press("e", expectRepeatPassthrough: true))
    #expect(try !press("a", expectRepeatPassthrough: true))
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("unreviewed-tap", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    for (index, target) in [app, other].enumerated() {
      app = target
      let consumed = try press(key)
      try #require(consumed)
      let deadline = ContinuousClock.now + .seconds(2)
      while callbacks.count <= index, ContinuousClock.now < deadline { await Task.yield() }
      try #require(callbacks.count == index + 1)
    }
    var edited = try #require(approved.file)
    edited.configurations[0].groups[1].workflows[0].isEnabled = false
    try bind(ConfigurationReader.parse(JSONEncoder().encode(edited)))
    #expect(try !press(key))
    edited.configurations[0].groups[1].workflows.removeAll()
    try bind(ConfigurationReader.parse(JSONEncoder().encode(edited)))
    #expect(try !press(key))
    #expect(callbacks == ["first", "second"])
    #expect(actions == ["com.apple.finder", "com.apple.finder"])
  }
}
#endif
