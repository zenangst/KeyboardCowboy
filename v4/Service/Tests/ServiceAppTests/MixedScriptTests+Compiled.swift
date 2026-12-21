import AppKit
@testable import Configuration
import Foundation
import KeyCodeSystem
import os
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime
#if DEBUG
  import KeyboardTriggers
  @testable import MachPortSystem
#endif

#if DEBUG
  extension MixedScriptTests {
    @Test(arguments: [
      "scoped",
      "shared",
      "missing",
      "repeat",
      "unowned",
      "changed",
      "revoked",
      "secure",
      "cancel",
      "cancel after submission",
      "late change",
      "family",
      "family partial",
      "family revoked",
      "family changed",
      "family duplicate",
      "family repeat",
      "family unowned",
    ])
    func `compiled keyboard script requires pinned bytes and independent grant`(scenario: String) async throws {
      let app = try injectedKeyboardTarget()
      let bundle = try #require(app.bundleIdentifier)
      let family = scenario.hasPrefix("family")
      let shared = family || scenario == "shared" || scenario == "unowned"
      let fixture = try await Fixture(
        keyboardBundle: bundle,
        shared: shared,
        repeatEnabled: scenario == "repeat",
        owner: !scenario.hasSuffix("unowned"),
        family: family ? scenario : nil,
      )
      let file = fixture.home.appending(path: "fixture.scpt")
      let bytes = Data("FasdUAS inert".utf8)
      if scenario != "missing" { try bytes.write(to: file) }
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: "config",
        groupID: "scripts",
        workflowID: "compiled",
      )
      let candidate = InlineShellApproval.keyboardReview(
        in: fixture.document,
        at: fixture.location,
        workflow: address,
        commandID: "file",
      )
      if ["missing", "repeat", "unowned", "family duplicate", "family repeat", "family unowned"].contains(scenario) {
        #expect(candidate == nil)
        return
      }
      let review = try #require(candidate)
      #expect(review.compiledAppleScript?.bytes == bytes)
      #expect((review.binding?.claimsSharedPrefix == true) == shared)
      try approveCompiledScript(fixture: fixture, address: address, review: review)
      guard let receipt = try approveScriptFamily(
        fixture: fixture,
        review: review,
        family: family,
        scenario: scenario,
      ) else { return }

      try await verifyCompiledDispatch(
        app: app,
        fixture: fixture,
        scenario: scenario,
        review: review,
        receipt: receipt,
      )
    }

    private func verifyScriptEdges(
      receipt: InlineShellApproval.Review,
      tap: MachPortSystem.EventTap.Context,
    ) throws {
      for key in try #require(receipt.binding?.keys) {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
        event.flags = .init(rawValue: key.flags)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.deliver(type: .keyDown, event: event) == nil)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        event.type = .keyUp
        #expect(tap.deliver(type: .keyUp, event: event) == nil)
      }
    }

    private func approveCompiledScript(
      fixture: Fixture,
      address: ConfigurationWriter.WorkflowAddress,
      review: InlineShellApproval.Review,
    ) throws {
      let manual = try #require(InlineShellApproval.review(
        in: fixture.document,
        at: fixture.location,
        workflow: address,
        commandID: "file",
      ))
      try InlineShellApproval.approve(manual, at: fixture.location)
      #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).isEmpty)
      try InlineShellApproval.revoke(manual, at: fixture.location)
      try InlineShellApproval.approve(review, at: fixture.location)
      #expect(!InlineShellApproval.isApproved(manual, at: fixture.location))
    }

    private func approveScriptFamily(
      fixture: Fixture,
      review: InlineShellApproval.Review,
      family: Bool,
      scenario: String,
    ) throws -> InlineShellApproval.Review? {
      var siblings: [InlineShellApproval.Review] = []
      if family {
        #expect(review.reservedLeaves.map(\.display).sorted() == ["1", "2", "3"])
        for i in 2 ... 3 {
          try Data("FasdUAS sibling \(i)".utf8).write(to: fixture.home.appending(path: "\(i).scpt"))
          let address = ConfigurationWriter.WorkflowAddress(
            configurationID: "config",
            groupID: "scripts",
            workflowID: "w\(i)",
          )
          let sibling = try #require(InlineShellApproval.keyboardReview(
            in: fixture.document,
            at: fixture.location,
            workflow: address,
            commandID: "s\(i)",
          ))
          #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).isEmpty)
          if i == 3, scenario == "family partial" { return nil }
          try InlineShellApproval.approve(sibling, at: fixture.location)
          siblings.append(sibling)
        }
        #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).count == 3)
      }
      let receipt = try #require(InlineShellApproval
        .approvedKeyboardReviews(in: fixture.document, at: fixture.location)["compiled"])
      if scenario == "family revoked" {
        let preview = try #require(InlineShellApproval.keyboardRevocationPreview(
          siblings[0], in: fixture.document, at: fixture.location,
        ))
        #expect(preview.affectedRoutes.map { $0.prefix { $0 != ":" } } == ["compiled", "w3"])
        #expect(InlineShellApproval.isApproved(receipt, at: fixture.location))
        try InlineShellApproval.revoke(siblings[0], at: fixture.location)
      }
      if scenario ==
        "family changed" { try Data("FasdUAS changed".utf8).write(to: fixture.home.appending(path: "3.scpt")) }
      if family, scenario != "family" {
        #expect(InlineShellApproval.approvedKeyboardReviews(in: fixture.document, at: fixture.location).isEmpty)
        #expect(!InlineShellApproval.isApproved(receipt, at: fixture.location))
      }
      return receipt
    }

    private func verifyCompiledDispatch(
      app: NSRunningApplication,
      fixture: Fixture,
      scenario: String,
      review: InlineShellApproval.Review,
      receipt: InlineShellApproval.Review,
    ) async throws {
      let file = fixture.home.appending(path: "fixture.scpt")
      let bytes = Data("FasdUAS inert".utf8)
      var calls = 0
      let runner = ServiceRunner(frontmostApplication: { app }, hasAccessibility: { true }, makeScriptDispatcher: {
        if scenario == "late change" { try? Data("FasdUAS changed".utf8).write(to: file) }
        var routes = Self.fakeRoutes()
        routes.reviewedAppleScriptFile = { snapshot in
          #expect(snapshot.bytes == bytes)
          calls += 1
          guard scenario == "cancel after submission" else { return nil }

          await Task.yield()
          withUnsafeCurrentTask { $0?.cancel() }
          return "late reply"
        }
        return .init(routes: routes)
      }, secureInput: { scenario == "secure" }, openEditor: { Issue.record("Unexpected editor") })
      runner.loadConfiguration(fixture.document)
      defer { runner.stop() }
      let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
      if scenario == "revoked" { try InlineShellApproval.revoke(review, at: fixture.location) }
      if scenario == "changed" { try Data("FasdUAS changed".utf8).write(to: file) }
      if !["scoped", "shared", "family"].contains(scenario) {
        let task = Task { try? await runner.run("compiled", origin: origin, keyboardShell: (fixture.location, receipt))
        }
        if scenario == "cancel" { task.cancel() }
        #expect(await task.value != .succeeded)
        #expect(calls == (scenario == "cancel after submission" ? 1 : 0))
        return
      }
      let (keyboard, tap) = try LegacyKeyboardMigrationTests().playbackKeyboard(app)
      defer { keyboard.stop(); keyboard.stopRemapping() }
      keyboard.replace(
        from: fixture.document,
        activeModeID: nil,
        shellLocation: fixture.location,
        canRunShell: { true },
        runShell: { id, _, token in
          do {
            #expect(try await runner.run(id, origin: origin, keyboardShell: (fixture.location, token)) == .succeeded)
          } catch { Issue.record(error) }
        },
        pressPeek: { _, _ in nil },
        releasePeek: { _, _ in },
        run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
      )
      try verifyScriptEdges(receipt: receipt, tap: tap)
      let deadline = ContinuousClock.now + .seconds(2)
      while calls == 0, ContinuousClock.now < deadline { await Task.yield() }
      #expect(calls == 1)
    }
  }
#endif
