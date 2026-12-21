import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
@testable import WindowFeature
import WorkflowRuntime

extension LegacyKeyboardMigrationTests {
  #if DEBUG
    @Test(arguments: [false, true])
    func `queued repeat cannot cross a keyboard interruption`(duringLookup: Bool) async throws {
      var file = try await globalFunctionLeaves(directory: FileManager.default.temporaryDirectory)
      if duringLookup {
        let resize = #"""
        {"windowManagementCommand":{"animationDuration":0,"kind":{"increaseSize":{"by":20,"direction":"leading",\#
        "padding":4,"constrainedToScreen":true}},"meta":{"id":"grow","enabled":true,"name":"Grow"}}}
        """#
        let draft = try await imported(
          [row("resize", #"{"key":"g","modifiers":["@"]}"#, command: resize, options: #""allowRepeat":false,"#)],
          bundle: "com.example.Source",
          groupID: "resizeGroup",
        )
        let group = try #require(draft.document.file?.configurations[0].groups.first)
        file.configurations[0].groups.append(group)
        try file.importOriginalKeyboardTriggers(in: "resizeGroup", layout: .current())
        file.requiresActivationReview = false
      }
      try await checkInterruptedRepeat(file, target: duringLookup ? "resize" : "fill", repeatID: "repeat")
    }

    func checkInterruptedRepeat(_ file: ConfigurationFile, target: String, repeatID: String) async throws {
      let bytes = try file.encoded()
      let document = try ConfigurationReader.parse(bytes)
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      let routes = file.approvedImportedKeyboardRoutes(layout: layout)
      let key = try #require(routes[repeatID]?.keys.first)
      let route = try #require(routes[target])
      let fixture = InterruptedRepeat(route: route, key: key)
      try await fixture.exercise(document, target: target, repeatID: repeatID)
      #expect(try file.encoded() == bytes)
      #expect(document.file?.approvedImportedKeyboardRoutes(layout: layout) == routes)
    }

    @MainActor private final class InterruptedRepeat {
      let route: ConfigurationFile.ImportedKeyboardRoute
      let key: ConfigurationFile.ImportedKeyboardRoute.Key
      var duringLookup: Bool { route.reviewedResize != nil }
      let app = RepeatTestApplication(), notifications = NotificationCenter()
      var secure = false, access = true, active = true
      var tap: MachPortSystem.EventTap.Context?
      var effects = 0, calls = 0, completed = 0, lookups = 0
      var suspendLookup = false
      var release: CheckedContinuation<Void, Never>?
      init(route: ConfigurationFile.ImportedKeyboardRoute, key: ConfigurationFile.ImportedKeyboardRoute.Key) {
        self.route = route
        self.key = key
        if let bundle = route.allowedBundles.first { app.bundle = bundle }
      }

      func makeKeyboard() -> KeyboardActivation {
        let keyboard = KeyboardActivation(
          makeRemapTap: { signature, handler, disruption in
            .init(
              syntheticSignature: signature,
              handler: handler,
              onDisruption: disruption,
              operations: .init(start: { [self] _, _, context in tap = context; return context }, stop: { _, _, _ in }),
            )
          },
          frontmost: { [self] in app }, canPost: { [self] in access },
          hasAccess: { [self] in access }, secureInput: { [self] in secure },
        )
        keyboard.makeBindingTap = { configuration in
          { signature, handler, disruption in
            .init(
              configuration: configuration,
              syntheticSignature: signature,
              handler: handler,
              onDisruption: disruption,
              operations: .init(start: { _, _, context in context }, stop: { _, _, _ in }),
            )
          }
        }
        return keyboard
      }

      func makeRunner() -> ServiceRunner {
        ServiceRunner(
          frontmostApplication: { [self] in app },
          hasAccessibility: { [self] in access },
          canPost: { [self] in access },
          focusedButtonWindow: { [self] owner in
            lookups += 1
            if suspendLookup { await withCheckedContinuation { release = $0 } }
            return .init(id: 43, pid: owner.processIdentifier, launchDate: owner.launchDate)
          },
          secureInput: { [self] in secure }, recordAction: { [self] action in
            switch action {
            case .originalSystem(.fillAllOpenWindows): #expect(!duringLookup)
            case let .management(kind): #expect(kind == route.reviewedResize?.kind)
            default: Issue.record("Unexpected effect"); return
            }
            effects += 1
          },
          openEditor: { Issue.record("Unexpected editor") },
        )
      }

      func exercise(_ document: ConfigurationDocument, target: String, repeatID: String) async throws {
        let keyboard = makeKeyboard()
        let host = ModifierRemapRuntime.Host(
          hasAccess: { [self] in access },
          secureInput: { [self] in secure },
          sessionActive: { [self] in active },
          keyHeld: { _ in false },
          notifications: notifications,
        )
        let runtime = ModifierRemapRuntime(keyboard: keyboard, host: host, isV3Running: { false })
        defer { release?.resume() }
        let runner = makeRunner()
        runner.loadConfiguration(document)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        var rule = ModifierRemapping.Document.WorkflowHold()
        rule.isEnabled = true
        try JSONEncoder().encode(ModifierRemapping.Document(workflowHold: rule)).write(to: url)
        defer { keyboard.stop(); runtime.stop(); runner.stop(); try? FileManager.default.removeItem(at: url) }
        func bind() {
          installBinding(document, keyboard: keyboard, runner: runner, repeatID: repeatID)
        }
        runtime.restoreKeyboardBindings = bind
        runtime.enable(from: url)
        try await waitFor { runtime.isWorkflowHoldActive }
        bind()
        try #require(try await runner.run(
          target,
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          matchedApplication: app,
          matchedWindowID: duringLookup ? 42 : nil,
        ) == .succeeded)
        for fault in ["timeout", "userInput", "secure", "permissions", "session", "sleep"] {
          try await interrupt(fault, keyboard: keyboard, runtime: runtime)
        }
        #expect(lookups == (duringLookup ? 12 : 0) && effects == 7)
      }

      func installBinding(
        _ document: ConfigurationDocument, keyboard: KeyboardActivation, runner: ServiceRunner, repeatID: String,
      ) {
        keyboard.replace(
          from: document,
          activeModeID: nil,
          pressPeek: { _, _ in nil },
          releasePeek: { _, _ in },
          run: { [self] id, pid in
            calls += 1
            #expect(id == repeatID)
            let interrupted = suspendLookup
            do {
              let result = try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid))
              #expect(result == (interrupted ? .noOp : .succeeded))
            } catch ServiceIPC.Failure.accessibilityRequired {
              #expect(interrupted && !access)
            } catch { Issue.record(error) }
            completed += 1
          },
        )
      }

      func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(ready())
      }

      func press(_ sink: MachPortSystem.EventTap.Context) throws {
        for down in [true, false] {
          let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down))
          event.flags = .init(rawValue: key.flags)
          event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
          let forwarded = sink.deliver(type: event.type, event: event)
          if down { try #require(forwarded == nil) }
        }
      }

      func interrupt(_ fault: String, keyboard: KeyboardActivation, runtime: ModifierRemapRuntime) async throws {
        let old = try #require(tap)
        let prior = effects, dispatched = calls
        suspendLookup = duringLookup
        try press(old)
        if duringLookup { try await waitFor { release != nil } }
        try await disrupt(fault, old: old, keyboard: keyboard)
        if access { try await waitFor { runtime.isWorkflowHoldActive && tap !== old } }
        if duringLookup {
          release?.resume()
          release = nil
          try await waitFor { completed == dispatched + 1 }
          suspendLookup = false
          access = true
        }
        let expected = dispatched + (duringLookup ? 1 : 0)
        #expect(effects == prior && calls == expected, "\(fault) stale replay")
        let recovered = try #require(tap)
        let baseline = effects
        try press(recovered)
        try await waitFor { effects > baseline && completed == expected + 1 }
        #expect(effects == prior + 1 && calls == expected + 1, "\(fault) recovery")
      }

      func disrupt(_ fault: String, old: MachPortSystem.EventTap.Context, keyboard: KeyboardActivation) async throws {
        switch fault {
        case "timeout": old.onDisruption(.timeout)
        case "userInput": old.onDisruption(.userInput)
        case "secure":
          secure = true
          notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
          secure = false
        case "permissions":
          access = false
          if !duringLookup {
            try await waitFor { !keyboard.isRemapping }
            access = true
          }
        case "session":
          active = false
          notifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
          active = true
          notifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        default:
          notifications.post(name: NSWorkspace.willSleepNotification, object: nil)
          notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
      }
    }
  #endif
}
