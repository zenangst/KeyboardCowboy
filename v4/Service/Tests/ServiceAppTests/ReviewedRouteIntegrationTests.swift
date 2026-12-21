#if DEBUG
  import AppKit
  @testable import Configuration
  import KeyboardTriggers
  import KeyCodeSystem
  @testable import MachPortSystem
  import os
  @testable import ServiceApp
  import ServiceIPC
  import Testing

  @MainActor
  struct ReviewedRouteIntegrationTests {
    @Test(arguments: [
      "first",
      "second",
      "partial",
      "revoked",
      "duplicate",
      "single",
      "mixed",
      "timed",
      "wrong side",
      "synthetic",
      "keyboard changed",
      "miss",
    ])
    func `isolated Shortcut family needs every grant and exact physical strokes`(scenario: String) async throws {
      let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      defer { try? FileManager.default.removeItem(at: home) }
      let targets = [UUID(), UUID()]
      let (document, reviews) = try await reviewShortcutFamily(
        home: home,
        location: location,
        targets: targets,
        scenario: scenario,
      )
      if ["duplicate", "single", "mixed", "timed"].contains(scenario) {
        #expect(reviews.isEmpty)
        return
      }
      try #require(reviews.count == 2)
      try InlineShellApproval.approve(reviews[0], at: location)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: location).isEmpty)
      if scenario != "partial" { try InlineShellApproval.approve(reviews[1], at: location) }
      if scenario == "revoked" { try InlineShellApproval.revoke(reviews[1], at: location) }
      let app = try injectedKeyboardTarget()
      let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
      var calls: [UUID] = []
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        secureInput: { false },
        runKeyboardShortcut: { calls.append($0); return "" },
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { keyboard.stop(); keyboard.stopRemapping(); runner.stop() }
      runner.loadConfiguration(document)
      bindShortcut(keyboard, document: document, location: location, runner: runner)
      let (selected, runs) = try deliverShortcutFamily(
        reviews: reviews,
        tap: tap,
        scenario: scenario,
      )
      let deadline = ContinuousClock.now + .seconds(2)
      while runs, calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
      #expect(calls == (runs ? [targets[selected]] : []))
    }

    private func bindShortcut(
      _ keyboard: KeyboardActivation, document: ConfigurationDocument, location: ConfigurationLocation,
      runner: ServiceRunner, completed: @escaping () -> Void = {},
    ) {
      keyboard.replace(
        from: document,
        activeModeID: nil,
        shellLocation: location,
        canRunShell: { true },
        runShell: { id, pid, token in
          do { #expect(try await runner.run(
            id,
            origin: .keyboardTrigger(processIdentifier: pid),
            keyboardShell: (location, token),
          ) == .succeeded) } catch { Issue.record(error) }
          completed()
        },
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
      )
    }

    private func reviewShortcutFamily(
      home: URL,
      location: ConfigurationLocation,
      targets: [UUID],
      scenario: String,
    ) async throws -> (ConfigurationDocument, [InlineShellApproval.Review]) {
      let rows = (0 ..< (scenario == "single" ? 1 : 2)).map { index in
        let leaf = index == 0 || scenario == "duplicate" ? "j" : "k"
        let timing = index == 1 && scenario == "timed" ? #""holdDuration":0.1,"# : ""
        return #"""
        {"id":"w\#(index)","name":"Leaf","execution":"concurrent",\#
        "commands":[{"runShortcut":{"shortcutIdentifier":"Item\#(index)","meta":{"id":"s\#(index)","enabled":true,\#
        "name":"Test"}}}],
         "trigger":{"keyboardShortcuts":{\#(timing)"shortcuts":[{"key":"Space","modifiers":["r$"]},\#
        {"key":"\#(leaf)"}]}}}
        """#
      }
      let legacy = home.appending(path: "legacy.json")
      try Data(
        #"""
        [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Group","workflows":[\#(rows.joined(separator: ","))]}]}]
        """#
        .utf8,
      ).write(to: legacy)
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy) {
        scenario == "mixed" ? [("Item0", targets[0])] : [("Item0", targets[0]), ("Item1", targets[1])]
      }
      var file = try #require(preview.document.file)
      file.requiresActivationReview = false
      let document = try ConfigurationReader.parse(file.encoded())
      try document.source.write(to: location.url)
      let reviews = rows.indices.compactMap { index in
        InlineShellApproval.keyboardReview(
          in: document,
          at: location,
          workflow: .init(configurationID: "c", groupID: "g", workflowID: "w\(index)"),
          commandID: "s\(index)",
        )
      }
      return (document, reviews)
    }

    private func deliverShortcutFamily(
      reviews: [InlineShellApproval.Review],
      tap: MachPortSystem.EventTap.Context,
      scenario: String,
    ) throws -> (Int, Bool) {
      let selected = scenario == "second" ? 1 : 0
      let keys = try #require(reviews[selected].binding?.keys)
      let ownsRoot = !["wrong side", "partial", "revoked"].contains(scenario)
      let runs = ["first", "second"].contains(scenario)
      for (i, key) in keys.enumerated() {
        let event = try #require(CGEvent(
          keyboardEventSource: nil,
          virtualKey: i == 1 && scenario == "miss" ? 0 : key.code,
          keyDown: true,
        ))
        event.flags = i == 0 && scenario == "wrong side" ? KeyboardTriggers.Modifier.leftShift
          .flags
          .union(.maskNonCoalesced) : .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: i == 1 && scenario == "synthetic" ? 42 : 0)
        event.setIntegerValueField(.keyboardEventKeyboardType, value: i == 1 && scenario == "keyboard changed" ? 2 : 1)
        let consumed = i == 0 ? ownsRoot : runs
        #expect((tap.deliver(type: .keyDown, event: event) == nil) == consumed)
        if consumed {
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
          #expect(tap.deliver(type: .keyDown, event: event) == nil)
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        }
        event.type = .keyUp
        #expect((tap.deliver(type: .keyUp, event: event) == nil) == consumed)
      }
      return (selected, runs)
    }
  }

  extension ReviewedRouteIntegrationTests {
    @Test(arguments: [
      "success",
      "ambiguous",
      "unowned",
      "timed",
      "duplicate",
      "cancel",
      "revoke",
      "late revoke",
      "retarget",
      "trigger",
      "owner removed",
      "secure",
      "F:success",
      "F:ambiguous",
      "F:timed",
      "F:duplicate",
      "F:cancel",
      "F:revoke",
      "F:late revoke",
      "F:retarget",
      "F:trigger",
      "F:secure",
      "F:letter",
      "F:arrow",
      "F:modified",
      "F:incoming",
    ])
    func `Shortcut keyboard review pins the UUID and never arms its prefix`(fixture: String) async throws {
      let standalone = fixture.hasPrefix("F:")
      let scenario = standalone ? String(fixture.dropFirst(2)) : fixture
      let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      defer { try? FileManager.default.removeItem(at: home) }
      let target = UUID()
      let legacy = try writeShortcutArchive(standalone: standalone, scenario: scenario, home: home)
      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy) {
        scenario == "ambiguous" ? [("Fixture", target), ("Fixture", UUID())] : [("Fixture", target)]
      }
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "leaf")
      var file = try #require(preview.document.file)
      if scenario == "duplicate" {
        file.configurations[0].groups[0].workflows[0].trigger = file.configurations[0].groups[0].workflows[1].trigger
      }
      if scenario == "incoming" {
        file.configurations[0].groups[0].workflows[0]
          .trigger = .init(#"{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"F8"}]}}"#)
      }
      let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      if scenario != "unowned" { try file.importOriginalKeyboardTriggers(in: "g", layout: layout) }
      #expect(try file.workflow(at: address).importedKeyboardRoute == nil)
      file.requiresActivationReview = false
      let document = try ConfigurationReader.parse(file.encoded())
      try document.source.write(to: location.url)
      guard let review = try shortcutReview(
        document, location: location, scenario: scenario, standalone: standalone, target: target,
      ) else { return }

      try await runShortcut(document, location: location, scenario: scenario, standalone: standalone, review: review)
    }

    private func shortcutReview(
      _ document: ConfigurationDocument, location: ConfigurationLocation, scenario: String,
      standalone: Bool, target: UUID,
    ) throws -> InlineShellApproval.Review? {
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "leaf")
      let candidate = InlineShellApproval.keyboardReview(in: document, at: location, workflow: address, commandID: "s")
      if ["ambiguous", "unowned", "timed", "duplicate", "letter", "arrow", "modified", "incoming"].contains(scenario) {
        #expect(candidate == nil)
        return nil
      }
      let review = try #require(candidate)
      #expect(review.shortcutID == target && !review.isKeyboardAppleScript)
      if standalone {
        #expect(review.binding?.keys.count == 1 && review.binding?.claimsSharedPrefix != true)
      } else {
        let file = try #require(document.file)
        let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
        var rules: [KeyboardTriggers.Rule] = []
        _ = file.approvedImportedKeyboardRoutes(layout: layout) { rules.append($0) }
        let index = try #require(rules.firstIndex { $0.workflowID == "leaf" })
        let binding = try #require(review.binding)
        rules[index] = KeyboardActivation.sharedShellRule(rules[index], binding: binding, requiresOwner: true)
        var session = KeyboardTriggers.SequenceSession(matcher: .init(rules: rules), timeout: .seconds(1))
        let blocked = session.receiveDecision(
          rules[index].signature,
          at: .zero,
          frontmostBundleIdentifier: "org.example.app",
        ) { $0 == "leaf" }
        #expect(blocked.match == .noMatch)
      }
      #expect(InlineShellApproval.review(in: document, at: location, workflow: address, commandID: "s") == nil)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: location).isEmpty)
      return review
    }

    private func runShortcut(
      _ document: ConfigurationDocument, location: ConfigurationLocation, scenario: String,
      standalone: Bool, review: InlineShellApproval.Review,
    ) async throws {
      let app = try injectedKeyboardTarget()
      var calls: [UUID] = []
      var notifications = 0
      let runner = ServiceRunner(
        frontmostApplication: { app },
        hasAccessibility: { true },
        presentNotification: { _, _ in notifications += 1; return true },
        secureInput: {
          if scenario == "late revoke" {
            do { try InlineShellApproval.revoke(review, at: location) } catch { Issue.record(error) }
          }
          return scenario == "secure"
        },
        runKeyboardShortcut: { calls.append($0); return "fixture" },
        openEditor: { Issue.record("Unexpected editor") },
      )
      defer { runner.stop() }
      runner.loadConfiguration(document)
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run("leaf", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
      }
      try InlineShellApproval.approve(review, at: location)
      let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["leaf"])
      #expect(InlineShellApproval.approvedSource(for: receipt, at: location) == nil)
      if ["retarget", "trigger", "owner removed"].contains(scenario) {
        try editShortcut(document, location: location, scenario: scenario, standalone: standalone, runner: runner)
      }
      if scenario == "revoke" { try InlineShellApproval.revoke(review, at: location) }
      if scenario != "success" {
        let task = Task { @MainActor in
          try? await runner.run(
            "leaf",
            origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
            keyboardShell: (location, receipt),
          )
        }
        if scenario == "cancel" { task.cancel() }
        let result = await task.value
        #expect(result != .succeeded && calls.isEmpty)
        return
      }
      let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      var completed = 0
      bindShortcut(keyboard, document: document, location: location, runner: runner) { completed += 1 }
      try deliverReviewedShortcut(standalone: standalone, receipt: receipt, tap: tap)
      let deadline = ContinuousClock.now + .seconds(2)
      while completed == 0, ContinuousClock.now < deadline { await Task.yield() }
      #expect(try completed == 1 && calls == [#require(review.shortcutID)] && notifications == 1)
    }

    private func editShortcut(
      _ document: ConfigurationDocument, location: ConfigurationLocation, scenario: String,
      standalone: Bool, runner: ServiceRunner,
    ) throws {
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "leaf")
      var file = try #require(document.file)
      if scenario == "retarget" {
        try file.setRunShortcut(at: address, commandID: "s", shortcutIdentifier: UUID().uuidString, variableName: "")
      } else if scenario == "trigger" {
        let old = try #require(file.workflow(at: address).trigger)
        try file.editWorkflow(at: address) { $0.trigger = .init(old.source.replacingOccurrences(
          of: standalone ? "F8" : #""j""#,
          with: standalone ? "F9" : #""k""#,
        )) }
      } else {
        file.configurations[0].groups[0].workflows[0].importedKeyboardRoute = nil
      }
      let edited = try ConfigurationReader.parse(file.encoded())
      try edited.source.write(to: location.url)
      runner.loadConfiguration(edited)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location).isEmpty)
    }

    private func writeShortcutArchive(
      standalone: Bool,
      scenario: String,
      home: URL,
    ) throws -> URL {
      let legacy = home.appending(path: "legacy.json")
      let timing = scenario == "timed" ? #""holdDuration":0.1,"# : ""
      let keys = switch scenario {
      case "letter": #"{"key":"a"}"#
      case "arrow": #"{"key":"←"}"#
      case "modified": #"{"key":"F8","modifiers":["@"]}"#
      default: standalone ? #"{"key":"F8"}"# : #"{"key":"Space","modifiers":["fn"]},{"key":"f"},{"key":"j"}"#
      }
      let source = #"""
      [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Group","workflows":[
        {"id":"owner","name":"Folder","commands":[{"openCommand":{"path":"\#(home.path)","meta":{"id":"open",\#
      "name":"Folder","enabled":true}}}],
         "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"f"},{"key":"a"}]}}},
        {"id":"leaf","name":"Shortcut","execution":"concurrent",\#
      "commands":[{"runShortcut":{"shortcutIdentifier":"Fixture","meta":{"id":"s","enabled":true,"name":"Test",\#
      "notification":"capsule"}}}],
         "trigger":{"keyboardShortcuts":{\#(timing)"shortcuts":[\#(keys)]}}}
      ]}]}]
      """#
      try Data(source.utf8).write(to: legacy)
      return legacy
    }

    private func deliverReviewedShortcut(
      standalone: Bool,
      receipt: InlineShellApproval.Review,
      tap: MachPortSystem.EventTap.Context,
    ) throws {
      let strokes = try #require(receipt.binding?.keys)
      for (index, key) in strokes.enumerated() {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = .init(rawValue: key.flags)
        if standalone {
          event.setIntegerValueField(.eventSourceUnixProcessID, value: 42)
          #expect(tap.deliver(type: .keyDown, event: event) != nil)
        }
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
        if index == strokes.count - 1 {
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
          for _ in 0 ..< 5 { #expect(tap.deliver(type: .keyDown, event: event) == nil) }
          event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        }
        event.type = .keyUp
        #expect(tap.deliver(type: .keyUp, event: event) == nil)
      }
    }
  }
#endif
