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
      let encodedData = try JSONEncoder().encode(path)
      let encoded = try #require(String(data: encodedData, encoding: .utf8))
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
        .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
        .document
      #expect(doc.file?.approvedImportedKeyboardRoutes(layout: layout)["pair"]?.reopenPath == path)
      try await verifyApplicationKeys(app: app, doc: doc, scenario: scenario)
    }

    private func verifyApplicationKeys(
      app: NSRunningApplication,
      doc: ConfigurationDocument,
      scenario: String,
    ) async throws {
      var calls: [String] = []
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        canPost: { true },
        focusedButtonWindow: { target in
          .init(
            id: scenario == "changed" && !calls.isEmpty ? 2 : 1,
            pid: target.processIdentifier,
            launchDate: target.launchDate,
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
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(doc)
      do {
        _ = try await runner.run(
          "pair",
          origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
          matchedApplication: app,
        )
      } catch {
        #expect(scenario == "changed")
      }
      #expect(calls == (scenario == "changed" ? ["open"] : ["open", "key"]))
    }

    @Test(arguments: ["switchSpace", "waitForAppToLaunch"], ["fn", "^"])
    func `shared open then menu requires a serial handoff to the saved application`(
      modifier: String,
      prefix: String,
    ) async throws {
      let apps = NSWorkspace.shared
        .runningApplications
        .filter { $0.launchDate != nil && $0.bundleURL?.pathExtension == "app" && $0.processIdentifier != getpid() }
      let target = try #require(apps.first { app in
        guard let id = app.bundleIdentifier else { return false }

        return NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1 && app.isFinishedLaunching
      })
      let source = try #require(apps.first { $0 != target })
      let url = try writeApplicationSequence(target: target, prefix: prefix, modifier: modifier)
      defer { try? FileManager.default.removeItem(at: url) }
      let (doc, route) = try await reviewApplicationPair(url: url)
      let state = Launch(source)
      let runner = ServiceRunner(
        frontmostApplication: { state.front },
        hasAccessibility: { true },
        pickOriginalMenuBar: { menu, app in
          #expect(app == target && menu.meta.id == "pick")
          state.calls.append("pick")
          return true
        }, launchForMenu: { command in
          #expect(command.modifiers == (modifier == "switchSpace" ? [.switchSpace] : [.waitForAppToLaunch]))
          state.calls.append("open")
          state.front = target
          return state.override?() ?? target
        },
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(doc)
      try await verifyApplicationHandoff(
        state: state,
        source: source,
        runner: runner,
        doc: doc,
        route: route,
      )
      await verifyLostHandoff(state: state, source: source, runner: runner, target: target)
    }

    private func writeApplicationSequence(
      target: NSRunningApplication,
      prefix: String,
      modifier: String,
    ) throws -> URL {
      let id = try #require(target.bundleIdentifier)
      let path = try #require(target.bundleURL?.path)
      let encodedPathData = try JSONEncoder().encode(path)
      let encodedPath = try #require(String(data: encodedPathData, encoding: .utf8))
      let json = #"""
      [{"id":"c","name":"Test","groups":[{"id":"apps","name":"Apps","workflows":[
        {"id":"pair","name":"Open and fill","execution":"serial",\#
      "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a","modifiers":["\#(prefix)"]},{"key":"y",\#
      "modifiers":["@"]}]}},
         "commands":[{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"org.example.disabled",\#
      "bundleName":"Other","displayName":"Other","path":"/Applications/Other.app"},"meta":{"id":"disabled",\#
      "name":"Other","enabled":false}}},
         {"applicationCommand":{"action":"open","modifiers":["\#(modifier)"],\#
      "application":{"bundleIdentifier":"\#(id)",\#
      "bundleName":"Target","displayName":"Target","path":\#(encodedPath)},"meta":{"id":"open","name":"Open",\#
      "enabled":true}}},
         {"menuBarCommand":{"meta":{"id":"pick","name":"Fill","enabled":true},\#
      "tokens":[{"menuItem":{"name":"Window"}},\#
      {"menuItem":{"name":"Fill"}}]}}]},
        {"id":"reserved","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a",\#
      "modifiers":["\#(prefix)"]},{"key":"z","modifiers":["fn"]}]}},"commands":[]}
      ]}]}]
      """#
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data(json.utf8).write(to: url)
      return url
    }
  }

  extension OriginalApplicationSequenceTests {
    private func reviewApplicationPair(
      url: URL,
    ) async throws -> (ConfigurationDocument, ConfigurationFile.ImportedKeyboardRoute) {
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
      #expect(file.configurations[0].groups[0].workflows[0].importedKeyboardRoute == nil)
      try file.importOriginalKeyboardTriggers(in: "apps", layout: layout)
      #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
      let doc = try await ConfigurationWriter
        .prepareActivationApproval(in: ConfigurationReader.parse(JSONEncoder().encode(file)))
        .document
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
      return (doc, route)
    }

    @MainActor private final class Launch {
      var front: NSRunningApplication
      var calls: [String] = []
      var override: (() -> NSRunningApplication)?
      init(_ source: NSRunningApplication) { front = source }
    }

    private func verifyApplicationHandoff(
      state: Launch,
      source: NSRunningApplication,
      runner: ServiceRunner,
      doc: ConfigurationDocument,
      route: ConfigurationFile.ImportedKeyboardRoute,
    ) async throws {
      var callback: MachPortSystem.EventTap.Context?
      let keyboard = KeyboardActivation(makeRemapTap: { signature, handler, disruption in
        .init(
          syntheticSignature: signature,
          handler: handler,
          onDisruption: disruption,
          operations: .init(start: { _, _, context in callback = context; return context }, stop: { _, _, _ in }),
        )
      }, frontmost: { state.front }, canPost: { true }, hasAccess: { true }, secureInput: { false })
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
            matchedApplication: app,
          ) == .succeeded) } catch { Issue.record(error) }
          finished = true
        },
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
    }

    private func verifyLostHandoff(
      state: Launch,
      source: NSRunningApplication,
      runner: ServiceRunner,
      target: NSRunningApplication,
    ) async {
      #expect(state.calls == ["open", "pick"])
      state.override = { source }
      state.front = source
      _ = try? await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: source.processIdentifier),
        matchedApplication: source,
      )
      #expect(state.calls == ["open", "pick", "open"])
      state.override = { [weak state] in state?.front = .current; return target }
      state.front = source
      _ = try? await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: source.processIdentifier),
        matchedApplication: source,
      )
      #expect(state.calls == ["open", "pick", "open", "open"])
      state.front = source
      state.override = { [weak runner] in runner?.setWorkflowsEnabled(false); return target }
      _ = try? await runner.run(
        "pair",
        origin: .keyboardTrigger(processIdentifier: source.processIdentifier),
        matchedApplication: source,
      )
      #expect(state.calls == ["open", "pick", "open", "open", "open"])
    }
  }
#endif
