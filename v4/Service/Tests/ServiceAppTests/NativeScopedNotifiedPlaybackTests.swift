import AppKit
import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
extension LegacyKeyboardMigrationTests {
  @Test(arguments: [false, true])
  func `native scoped notified playback requires explicit keyboard review`(upgrading: Bool) async throws {
    let app = try injectedKeyboardTarget()
    let bundle = try #require(app.bundleIdentifier)
    let other = try injectedKeyboardTarget(excluding: bundle)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "play")
    let source = try await scopedNotifiedSource(bundle: bundle, opaque: upgrading)
    let proposal = try #require(source.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"])
    #expect(source.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let pending = try await scopedNotifiedUpgrade(source, upgrading: upgrading, layout: layout)
    let staged = try #require(pending.file)
    let row = try staged.workflow(at: address)
    #expect(staged.requiresActivationReview && staged.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    #expect(row.importedKeyboardRoute == nil && row.commands.first?.legacyPayload == nil)
    #expect(!staged.executionSupport(for: row).isRunnable && !row.hasOnlyRepeatableCommands)
    #expect(staged.legacyKeyboardRoutes(layout: layout, requireMarker: false)["play"] == proposal)
    let withoutMarker = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    #expect(withoutMarker.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let preview = try staged.previewOriginalKeyboardTrigger(at: address, layout: layout)
    #expect(preview.newShellProposals.isEmpty && preview.file.requiresActivationReview)
    #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let reviewed = try ConfigurationReader.parse(preview.file.encoded())
    let chord = try #require(proposal.keys.first)
    try assertScopedInputPassesThrough(reviewed, key: chord, app: app)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: reviewed).document
    #expect(approved.file?.approvedImportedKeyboardRoutes(layout: layout) == ["play": proposal])
    try assertScopedInputPassesThrough(approved, key: chord, app: other)
    try await verifyScopedNotifiedDispatch(approved, route: proposal, app: app, other: other)
  }

  @Test(arguments: ["disabled", "disabledGroup", "unscoped", "repeat", "conflict", "stale", "pending", "caller"])
  func `opaque notified rows without an exact review opportunity stay withheld`(_ scenario: String) async throws {
    let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
    var source = try await scopedNotifiedSource(bundle: "org.example.Source", opaque: true)
    var group = source.configurations[0].groups[0]
    switch scenario {
    case "disabled": group.workflows[0].isEnabled = false
    case "disabledGroup": group.isEnabled = false
    case "unscoped": group.rule = nil
    case "repeat":
      group.workflows[0].trigger = .init(#"{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["@"]}]}}"#)
    case "conflict":
      group.workflows.append(.init(
        id: "blocked", name: "Later claim", isEnabled: true, commands: [], trigger: group.workflows[0].trigger,
      ))
    case "stale":
      let proposals = source.legacyKeyboardRoutes(layout: layout, requireMarker: false)
      group.workflows[0].importedKeyboardRoute = proposals["play"]
      group.workflows[0].importedKeyboardRoute?.dispatchesRepeat = true
    case "pending": source.requiresActivationReview = true
    default:
      group.workflows.append(.init(id: "caller", name: "Saved caller", isEnabled: true, commands: [
        .init(id: "call", name: "Call", isEnabled: true, kind: "runWorkflow",
              content: .runWorkflow(.init(workflowID: "play", meta: .init(id: "call")))),
      ]))
    }
    source.configurations[0].groups[0] = group
    let pending = try await scopedNotifiedUpgrade(source, upgrading: true, layout: layout)
    let candidate = try #require(pending.file)
    let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "play")
    #expect(throws: ConfigurationWriter.SaveError.workflowNotFound) { try candidate.workflow(at: address) }
    #expect(candidate.configurations[0].groups[0].keyboardClaimRows.contains { $0.id == "play" })
  }

  private func scopedNotifiedSource(bundle: String, opaque: Bool) async throws -> ConfigurationFile {
    let archive = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[
    {"id":"first","key":"a","modifiers":["r$"]},{"id":"second","key":"b"}]}}},
    "meta":{"id":"keys","enabled":true,"name":"Playback","notification":"capsule"}}}
    """#
    let chord = #"{"key":"g","modifiers":["@"]}"#
    let play = row("play", chord, command: archive, options: #""allowRepeat":false,"#)
    let draft = try await imported([play], bundle: bundle)
    var file = try #require(draft.document.file)
    file.requiresActivationReview = false
    if opaque {
      file.configurations[0].groups[0].workflows[0].commands[0] = .init(
        id: "keys", name: "Playback", isEnabled: true, kind: "keyboardCommand",
        content: .unsupported, legacyPayload: .init(archive),
      )
    } else {
      file.configurations[0].groups[0].workflows[0].preventsManualExecution = true
    }
    file.configurations[0].groups[0].workflows.append(.init(
      id: "repeat", name: "Repeat Last", isEnabled: true, commands: [
        .init(id: "repeat-command", name: "Repeat Last", isEnabled: true, kind: "repeatLastWorkflow",
              content: .repeatLastWorkflow(.init(id: "repeat-command"))),
      ],
    ))
    return file
  }

  private func scopedNotifiedUpgrade(
    _ source: ConfigurationFile, upgrading: Bool, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws -> ConfigurationDocument {
    guard upgrading else {
      var pending = source
      pending.requiresActivationReview = true
      return try ConfigurationReader.parse(pending.encoded())
    }

    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try source.encoded().write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.NativePublication(upgrading: url, layout: layout).document
  }

  private func verifyScopedNotifiedDispatch(
    _ approved: ConfigurationDocument, route: ConfigurationFile.ImportedKeyboardRoute,
    app: NSRunningApplication, other: NSRunningApplication,
  ) async throws {
    let sequence = try #require(route.generatedKeyboardSequence)
    let key = try #require(route.keys.first)
    #expect(route.dispatchesRepeat != true && !route.usesPlaybackEdges)
    #expect(sequence.meta.notification == .capsule)
    let foreground = ScopedForeground(app)
    var posts = 0
    var notices: [SavedCommandNotification.Event] = []
    let runner = ServiceRunner(
      frontmostApplication: { foreground.app },
      hasAccessibility: { true },
      canPost: { true },
      presentNotification: { id, event in
        #expect(id == "keys")
        notices.append(event)
        return true
      },
      postKeyboardSequence: { actual, _, target in
        #expect(actual == sequence && target == app)
        posts += 1
        return true
      },
      openEditor: {},
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("play") }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("play", origin: .keyboardTrigger(processIdentifier: app.processIdentifier))
    }
    foreground.app = other
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("play", origin: .keyboardTrigger(processIdentifier: other.processIdentifier),
                           matchedApplication: other)
    }
    foreground.app = app
    let outcomes = try await scopedNotifiedPress(approved, key: key, app: app, runner: runner)
    #expect(outcomes == [.succeeded] && posts == 1 && notices.isEmpty)
    #expect(runner.repeatHistory.workflowID == nil)
    #expect(try await runner.run("repeat") == .noOp)
    runner.repeatHistory.scheduled("play", eligible: true)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("repeat") }
  }

  private func scopedNotifiedPress(
    _ approved: ConfigurationDocument, key: ConfigurationFile.ImportedKeyboardRoute.Key,
    app: NSRunningApplication, runner: ServiceRunner,
  ) async throws -> [ServiceIPC.RunOutcome] {
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    let origin = WorkflowRuntime.Origin.keyboardTrigger(processIdentifier: app.processIdentifier)
    var outcomes: [ServiceIPC.RunOutcome] = []
    keyboard.replace(
      from: approved, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Playback must capture its foreground recipient") },
      runMatchedMenu: { id, target in
        do {
          try await outcomes.append(runner.run(id, origin: origin, matchedApplication: target))
        } catch { Issue.record(error) }
      },
    )
    #expect(try scopedKey(.keyDown, key: key, tap: tap) == nil)
    #expect(try scopedKey(.keyDown, key: key, tap: tap, repeating: true) == nil)
    #expect(try scopedKey(.keyUp, key: key, tap: tap) != nil)
    let deadline = ContinuousClock.now + .seconds(1)
    while outcomes.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    return outcomes
  }

  private func assertScopedInputPassesThrough(
    _ document: ConfigurationDocument, key: ConfigurationFile.ImportedKeyboardRoute.Key, app: NSRunningApplication,
  ) throws {
    let (keyboard, tap) = try playbackKeyboard(app)
    defer { keyboard.stop(); keyboard.stopRemapping() }
    keyboard.replace(
      from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected workflow dispatch") },
      runMatchedMenu: { _, _ in Issue.record("Unexpected playback dispatch") },
    )
    #expect(try scopedKey(.keyDown, key: key, tap: tap) != nil)
    #expect(try scopedKey(.keyUp, key: key, tap: tap) != nil)
  }

  private func scopedKey(
    _ type: CGEventType, key: ConfigurationFile.ImportedKeyboardRoute.Key,
    tap: MachPortSystem.EventTap.Context, repeating: Bool = false,
  ) throws -> CGEvent? {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: type == .keyDown))
    event.flags = .init(rawValue: key.flags)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
    return tap.deliver(type: type, event: event)
  }
}

@MainActor
private final class ScopedForeground {
  var app: NSRunningApplication

  init(_ app: NSRunningApplication) { self.app = app }
}
