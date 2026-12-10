#if DEBUG
  import AppKit
  import Commands
  @testable import Configuration
  import KeyboardTriggers
  import KeyCodeSystem
  @testable import MachPortSystem
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  @MainActor
  struct SavedDestinationFamilyTests {
    @Test func `individually reviewed website leaves preserve the saved command and leave unsupported siblings unavailable`() async throws {
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let defaultDestination = #"{"openCommand":{"path":"https://example.invalid/a%2Fb?q=x+y#anchor","meta":{"id":"default","name":"Default","enabled":true,"notification":"capsule"}}}"#
      let browser = #"{"openCommand":{"application":{"bundleIdentifier":"com.apple.Safari","bundleName":"Safari","displayName":"Safari","path":"/Applications/Safari.app"},"path":"https://example.invalid/explicit","meta":{"id":"browser","name":"Browser","enabled":true}}}"#
      let app = #"{"applicationCommand":{"application":{"bundleIdentifier":"com.apple.Safari.WebApp.Example","bundleName":"WebApp","displayName":"WebApp","path":"/Example.app"},"action":"peek","meta":{"id":"app","name":"App","enabled":true}}}"#
      let disabledURL = defaultDestination.replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false"#)
      func row(_ id: String, _ leaf: String, _ commands: String, hold: Bool = false) -> String {
        let delay = hold ? #""holdDuration":0.1,"# : ""
        return #"{"id":"\#(id)","name":"\#(id)","execution":"concurrent","commands":[\#(commands)],"trigger":{"keyboardShortcuts":{\#(delay)"allowRepeat":false,"shortcuts":[{"key":"⇥","modifiers":["^"]},\#(leaf)]}}}"#
      }
      let held = row("default", #"{"key":"y"}"#, defaultDestination, hold: true)
      let explicit = row("browser", #"{"key":"i","modifiers":["^"]}"#, browser)
      let switchSpace = row("app", #"{"key":"i"}"#, disabledURL + "," + app)
      let unsupportedCommand = #"{"scriptCommand":{"meta":{"id":"script","name":"Script","enabled":true}}}"#
      let blocked = row("blocked", #"{"key":"d"}"#, unsupportedCommand)
      let shadow = row("shadow", #"{"key":"y"}"#, unsupportedCommand)
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: url) }
      func candidate(_ rows: [String], bridgeDisabled: Bool = true) async throws -> ConfigurationFile {
        let source = #"[{"id":"c","name":"Example","groups":[{"id":"g","name":"Destinations","workflows":[\#(rows.joined(separator: ","))]},{"id":"bridge","name":"Duplicate","disabled":\#(bridgeDisabled),"workflows":[\#(shadow)]}]}]"#
        try Data(source.utf8).write(to: url)
        let imported = try await ConfigurationWriter.prepareLegacyImport(from: url)
        var file = try #require(imported.document.file)
        let index = try #require(file.configurations[0].groups[0].workflows.firstIndex { $0.id == "app" })
        let saved = file.configurations[0].groups[0].workflows[index].commands[1]
        guard case var .application(command) = saved.content else { throw CocoaError(.coderInvalidValue) }

        command.action = .open
        command.modifiers = [.switchSpace]
        file.configurations[0].groups[0].workflows[index].commands[1] = .init(
          id: saved.id, name: saved.name, isEnabled: saved.isEnabled, kind: saved.kind,
          content: .application(command), legacyPayload: saved.legacyPayload,
        )
        return file
      }

      var file = try await candidate([held, explicit, switchSpace, blocked])
      try file.importOriginalKeyboardTriggers(in: "g", layout: layout)
      #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded())).document
      let active = try #require(approved.file)
      let routes = active.approvedImportedKeyboardRoutes(layout: layout)
      #expect(Set(routes.keys) == ["default", "browser", "app"])
      #expect(routes.values.allSatisfy { $0.claimsSharedPrefix == true && $0.prefixHoldMilliseconds == nil && $0.allowedBundles.isEmpty })
      #expect(routes["browser"]?.keys.last?.flags != routes["app"]?.keys.last?.flags)

      var partialReview = active
      partialReview.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
      #expect(Set(partialReview.approvedImportedKeyboardRoutes(layout: layout).keys) == ["browser", "app"])
      var shadowed = try await candidate([held, explicit, switchSpace, blocked], bridgeDisabled: false)
      try shadowed.importOriginalKeyboardTriggers(in: "g", layout: layout)
      #expect(Set(shadowed.legacyKeyboardRoutes(layout: layout, requireMarker: false).keys) == ["browser", "app"])
      var timedOwner = try await candidate([explicit, switchSpace, blocked, held])
      try timedOwner.importOriginalKeyboardTriggers(in: "g", layout: layout)
      #expect(!timedOwner.hasImportedKeyboardRoutes)

      let target = try #require(NSWorkspace.shared.frontmostApplication)
      var opened: [Command.Open] = []
      var notifications = 0
      let runner = ServiceRunner(frontmostApplication: { target }, presentCapsule: { _, event in
        if case .success("Default") = event { notifications += 1 }
        return true
      }, runApplication: { _, _, _ in Issue.record("Unexpected bundle fallback"); return false },
      openOriginalDestination: { opened.append($0) }, openEditor: { Issue.record("Unexpected editor") })
      defer { runner.stop() }
      runner.loadConfiguration(approved)
      var context: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disrupted in
        .init(syntheticSignature: signature, handler: handler, onDisruption: disrupted,
              operations: .init(start: { _, _, ctx in context = ctx; return ctx }, stop: { _, _, _ in }))
      }, frontmost: { target }, canPost: { true }, hasAccess: { true }, secureInput: { false }, postReplay: { _, _ in Issue.record("Unexpected replay") })
      try keyboard.startRemapping(remap: { _ in true }, onDisruption: { _ in })
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var callbacks: [String] = []
      keyboard.replace(from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in }, run: { id, pid in
        do { #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded) }
        catch { Issue.record(error) }
        callbacks.append(id)
      })
      let tap = try #require(context)
      func press(_ signature: KeyboardTriggers.Signature, swallowed: Bool) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: signature.keyCode, keyDown: true))
        event.flags = .init(rawValue: signature.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect((tap.deliver(type: .keyDown, event: event) == nil) == swallowed)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect((tap.deliver(type: .keyDown, event: event) == nil) == swallowed)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        event.type = .keyUp
        #expect((tap.deliver(type: .keyUp, event: event) == nil) == swallowed)
      }
      let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      let root = try #require(routes["default"]?.keys.first?.signature)
      try press(#require(compiler.signature(for: .init(key: "⇥", modifiers: [.rightControl]))), swallowed: false)
      for (key, swallowed) in [("d", true), ("i", true), ("z", false)] {
        try press(root, swallowed: true)
        try press(#require(compiler.signature(for: .init(key: key, modifiers: []))), swallowed: swallowed)
      }
      for (index, id) in ["default", "browser"].enumerated() {
        try press(root, swallowed: true)
        try press(#require(routes[id]?.keys.last?.signature), swallowed: true)
        for _ in 0 ..< 200 where callbacks.count <= index { try await Task.sleep(for: .milliseconds(2)) }
      }
      #expect(callbacks == ["default", "browser"])
      for id in ["blocked", "app"] {
        await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
          try await runner.run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier))
        }
      }
      #expect(opened.map(\.path) == ["https://example.invalid/a%2Fb?q=x+y#anchor", "https://example.invalid/explicit"])
      #expect(opened.first?.application == nil && opened.last?.application?.bundleIdentifier == "com.apple.Safari")
      #expect(notifications == 1)
    }
  }
#endif
