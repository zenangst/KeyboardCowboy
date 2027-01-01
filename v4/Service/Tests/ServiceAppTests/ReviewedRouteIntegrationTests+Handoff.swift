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

extension ReviewedRouteIntegrationTests {
  @Test(arguments: [
    "success", "invalid count", "copy failed", "revoked", "focus lost", "restored copy ID", "secure input",
  ])
  func `selection handoff requires one exact keyboard review and successful copy`(scenario: String) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: home) }
    let app = RepeatTestApplication()
    let bundle = try #require(app.bundleIdentifier)
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Sites","rule":{"allowedBundleIdentifiers":["\#(bundle)",\#
    "org.example.Site"]},
    "workflows":[{"id":"w","name":"Selection","execution":"serial","commands":[
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"/fixture/tool count"}},"meta":{"id":"start",\#
    "enabled":true,"name":"Count","variableName":"BEFORE"}}},
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"c",\#
    "modifiers":["@"]}]}}},"meta":{"id":"copy","name":"Copy","enabled":true,"delay":10}}},
    {"scriptCommand":{"kind":"sh","source":{"inline":{"_0":"/fixture/tool $BEFORE"}},"meta":{"id":"finish",\#
    "enabled":true,"name":"Finish"}}}],
    "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"g","modifiers":["r@"]}]}}}]}]}]
    """#
    let legacy = home.appending(path: "legacy.json")
    try Data(source.utf8).write(to: legacy)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
    let document = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    try document.source.write(to: location.url)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")
    let review = try #require(InlineShellApproval.keyboardReview(
      in: document,
      at: location,
      workflow: address,
      commandID: "start",
    ))
    #expect(review.copyHandoff?.finalSource == "/fixture/tool $BEFORE")
    #expect(review.binding?.allowedBundles.count == 2)
    #expect(InlineShellApproval
      .keyboardReview(in: document, at: location, workflow: address, commandID: "finish") == nil)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: document, at: location).isEmpty)
    try InlineShellApproval.approve(review, at: location)
    if scenario == "restored copy ID" {
      try verifyCopyIdentityChange(document, location: location, address: address)
      return
    }
    try await verifySelectionHandoff(
      location: location,
      app: app,
      document: document,
      review: review,
      scenario: scenario,
    )
  }

  private func verifyCopyIdentityChange(
    _ document: ConfigurationDocument, location: ConfigurationLocation, address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    var file = try #require(document.file)
    let row = try file.workflow(at: address).commands[1]
    let copy = try #require(row.editableKeyboardSequence)
    let key = try #require(copy.layoutPlayback?.keys.first)
    #expect(key.shortcutID == nil)
    file.configurations[0].groups[0].workflows[0].commands[1] = .init(
      id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
      content: .keyboardSequence(.init(
        layoutPlayback: .init(keys: [.init(label: key.label, modifiers: key.modifiers, shortcutID: "nested")],
                              iterations: 1),
        meta: copy.meta,
      )),
    )
    let edited = try ConfigurationReader.parse(file.encoded())
    try edited.source.write(to: location.url)
    let current = try #require(InlineShellApproval.keyboardReview(
      in: edited, at: location, workflow: address, commandID: "start",
    ))
    #expect(current.binding == receipt.binding)
    #expect(current.copyHandoff?.copy.reviewedPlayback == copy)
    #expect(!InlineShellApproval.isApproved(receipt, at: location))
    #expect(!InlineShellApproval.isApproved(current, at: location))
    #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location).isEmpty)
    try InlineShellApproval.approve(current, at: location)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location)["w"] != nil)
  }

  private func verifySelectionHandoff(
    location: ConfigurationLocation,
    app: NSRunningApplication,
    document: ConfigurationDocument,
    review: InlineShellApproval.Review,
    scenario: String,
  ) async throws {
    let receipt = try #require(InlineShellApproval.approvedKeyboardReviews(in: document, at: location)["w"])
    let calls = OSAllocatedUnfairLock(initialState: [String]())
    var current: NSRunningApplication? = app
    let runner = ServiceRunner(
      frontmostApplication: { current },
      hasAccessibility: { true },
      canPost: { true },
      makeScriptDispatcher: {
        ServiceInlineShellTests.shellDispatcher { _ in
          Issue.record("Unexpected shell interpolation")
          return nil
        } reviewedShellFile: { args in
          #expect(args.first == "/fixture/tool" && args.count == 2)
          calls.withLock { $0.append(args.last ?? "") }
          return scenario == "invalid count" ? "42;false" : "42"
        }
      },
      secureInput: { scenario == "secure input" },
      postKeyboardSequence: { sequence, _, target in
        #expect(target == app && sequence.layoutPlayback?.keys.first?.label == "c")
        calls.withLock { $0.append("copy") }
        if scenario == "revoked" { try InlineShellApproval.revoke(review, at: location) }
        if scenario == "focus lost" { current = nil }
        return scenario != "copy failed"
      },
      openEditor: { Issue.record("Unexpected Editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(document)
    let run = {
      try await runner.run("w", origin: .keyboardTrigger(processIdentifier: app.processIdentifier),
                           keyboardShell: (location, receipt))
    }
    if scenario == "secure input" {
      await #expect(throws: ServiceIPC.Failure.staleConfiguration) { try await run() }
      #expect(calls.withLock { $0 }.isEmpty)
      return
    }
    let result = try? await run()
    #expect((result == .succeeded) == (scenario == "success"))
    let recorded = calls.withLock { $0 }
    #expect(recorded == (scenario == "success" ? ["count", "copy", "42"] : scenario == "invalid count" ? ["count"] : [
      "count",
      "copy",
    ]))
    if scenario == "success" {
      try verifyFinishRevisionChange(document, at: location)
    }
  }

  private func verifyFinishRevisionChange(
    _ document: ConfigurationDocument, at location: ConfigurationLocation,
  ) throws {
    var file = try #require(document.file)
    file.configurations[0].groups[0].workflows[0].commands[2].inlineShellRevision = UUID()
    let edited = try ConfigurationReader.parse(JSONEncoder().encode(file))
    try edited.source.write(to: location.url)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: edited, at: location).isEmpty)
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
}
#endif
